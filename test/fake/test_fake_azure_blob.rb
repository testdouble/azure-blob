# frozen_string_literal: true

require_relative "test_helper"
require "json"

# How the fake picks the requests that get a fault, and the control requests another process uses to steer it.
class TestFakeAzureBlob < FakeTestCase
  def test_a_fault_is_used_once_by_default
    client.create_block_blob("photo.jpg", "content")
    fake.inject("GetBlob", :server_busy)

    assert_raises(AzureBlob::Http::Error) { client.get_blob("photo.jpg") }
    assert_equal "content", client.get_blob("photo.jpg")
  end

  def test_a_fault_can_let_requests_through_first
    fake.inject("PutBlob", :server_busy, after: 2)

    client.create_block_blob("1.jpg", "content")
    client.create_block_blob("2.jpg", "content")
    assert_raises(AzureBlob::Http::Error) { client.create_block_blob("3.jpg", "content") }
  end

  def test_a_fault_can_match_blob_names_with_a_pattern
    fake.inject(:any, :server_busy, key: /\Avariants\//, times: :always)

    client.create_block_blob("photo.jpg", "content")
    assert_raises(AzureBlob::Http::Error) { client.create_block_blob("variants/photo.jpg", "content") }
  end

  # The same seed picks the same requests on every run.
  def test_faults_picked_at_random_follow_the_seed
    fake.inject("PutBlob", :server_busy, rate: 0.5, seed: 42)

    statuses = 10.times.map do |index|
      client.create_block_blob("#{index}.jpg", "content")
      201
    rescue AzureBlob::Http::Error => error
      error.status
    end

    assert_equal [ 503, 201, 201, 201, 503, 503, 503, 201, 201, 201 ], statuses
  end

  def test_a_truncated_body_keeps_the_announced_length
    client.create_block_blob("photo.jpg", "0123456789")
    fake.inject("GetBlob", :truncated_body, bytes: 4)

    response = raw_get("/private/photo.jpg")

    assert_equal "10", response[:headers]["content-length"]
    assert_equal "0123", response[:body]
  end

  def test_an_unknown_fault_is_refused
    error = assert_raises(ArgumentError) { fake.inject("PutBlob", :meteor_strike) }

    assert_match "Unknown fault :meteor_strike", error.message
  end

  def test_an_unknown_operation_is_refused
    error = assert_raises(ArgumentError) { fake.inject("PutBlobs", :server_busy) }

    assert_match "Unknown operation PutBlobs", error.message
  end

  def test_faults_and_the_log_over_http
    control = Net::HTTP.new("127.0.0.1", fake.port)
    control.post("/_fake/faults", JSON.generate(operation: "PutBlob", fault: "server_busy", times: 2), "Content-Type" => "application/json")

    2.times { assert_raises(AzureBlob::Http::Error) { client.create_block_blob("photo.jpg", "content") } }
    client.create_block_blob("photo.jpg", "content")
    requests = JSON.parse(control.get("/_fake/requests").body)

    assert_equal [ 503, 503, 201 ], requests.map { |request| request["status"] }
    assert_equal [ "server_busy", "server_busy", nil ], requests.map { |request| request["fault"] }
  end

  def test_reset_over_http
    client.create_block_blob("photo.jpg", "content")

    Net::HTTP.new("127.0.0.1", fake.port).post("/_fake/reset", "", "Content-Type" => "application/json")

    assert_equal false, client.blob_exist?("photo.jpg")
    assert_equal [ "GetBlobProperties" ], fake.operations
  end

  private

  # A signed GET that reads the raw answer, to see what Net::HTTP would hide.
  def raw_get(path)
    uri = client.signed_uri(path.delete_prefix("/private/"), permissions: "r", expiry: (Time.now + 60).utc.iso8601)
    socket = TCPSocket.new("127.0.0.1", fake.port)
    socket.write("GET #{uri.request_uri} HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
    head, body = socket.read.split("\r\n\r\n", 2)
    headers = head.lines.drop(1).to_h { |line| line.chomp.split(": ", 2).then { |name, value| [ name.downcase, value ] } }
    { headers:, body: }
  ensure
    socket&.close
  end
end
