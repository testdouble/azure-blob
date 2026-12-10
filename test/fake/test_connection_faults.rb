# frozen_string_literal: true

require_relative "test_helper"

# The connection breaks, or the answer comes late. Net::HTTP sends GET, HEAD, PUT and DELETE
# a second time when the connection breaks before the answer, so one break does not reach the caller.
class TestConnectionFaults < FakeTestCase
  def test_a_reset_connection_on_get_blob_is_retried_once
    client.create_block_blob("photo.jpg", "content")
    fake.inject("GetBlob", :reset_connection)

    assert_equal "content", client.get_blob("photo.jpg")
    assert_equal [ "PutBlob", "GetBlob", "GetBlob" ], fake.operations
  end

  def test_a_connection_closed_before_the_answer_is_retried_once
    fake.inject("PutBlob", :close_connection)

    client.create_block_blob("photo.jpg", "content")

    assert_equal [ "PutBlob", "PutBlob" ], fake.operations
    assert_equal "content", client.get_blob("photo.jpg")
  end

  # The blob is written, the answer is lost, and Net::HTTP writes it again. Put Blob can be sent twice safely.
  def test_a_lost_put_blob_answer_is_sent_again
    fake.inject("PutBlob", :lost_response)

    client.create_block_blob("photo.jpg", "content")

    assert_equal [ "PutBlob", "PutBlob" ], fake.operations
    assert_equal "content", client.get_blob("photo.jpg")
  end

  def test_a_slow_answer_past_the_read_timeout_is_retried_once
    client.create_block_blob("photo.jpg", "content")
    connection_pool = Net::HTTP::Persistent.new(name: "fake-azure-blob-test")
    connection_pool.read_timeout = 0.2
    fake.inject("GetBlob", :slow_response, seconds: 1)

    assert_equal "content", client(connection_pool:).get_blob("photo.jpg")
    assert_equal [ "PutBlob", "GetBlob", "GetBlob" ], fake.operations
  ensure
    connection_pool&.shutdown
  end

  # Azure closes idle connections. A persistent connection closed by Azure is replaced before the next request.
  def test_a_persistent_connection_closed_while_idle_is_replaced
    fake.idle_timeout = 0.1
    persistent_client = client(persistent_connections: true)
    persistent_client.create_block_blob("photo.jpg", "content")
    sleep 0.3

    assert_equal "content", persistent_client.get_blob("photo.jpg")
    assert_equal [ "PutBlob", "GetBlob" ], fake.operations
  end
end
