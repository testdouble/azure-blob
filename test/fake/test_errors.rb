# frozen_string_literal: true

require_relative "test_helper"

# Azure answers with an error.
class TestErrors < FakeTestCase
  def test_server_busy_on_put_blob_raises_and_writes_nothing
    fake.inject("PutBlob", :server_busy)

    error = assert_raises(AzureBlob::Http::Error) { client.create_block_blob("photo.jpg", "content") }

    assert_equal 503, error.status
    assert_equal "ServerBusy", error.code
    assert_equal false, client.blob_exist?("photo.jpg")
  end

  def test_internal_error_on_get_blob_raises
    client.create_block_blob("photo.jpg", "content")
    fake.inject("GetBlob", :internal_error, times: :always)

    error = assert_raises(AzureBlob::Http::Error) { client.get_blob("photo.jpg") }

    assert_equal 500, error.status
    assert_equal "InternalError", error.code
  end

  def test_operation_timed_out_raises_a_timeout_error
    client.create_block_blob("photo.jpg", "content")
    fake.inject("GetBlob", :operation_timed_out, times: :always)

    error = assert_raises(AzureBlob::Http::TimeoutError) { client.get_blob("photo.jpg") }

    assert_equal 500, error.status
    assert_equal "OperationTimedOut", error.code
  end

  # Azure can time out after the write happened. The client gets an error, and the blob is there.
  def test_a_write_that_times_out_can_still_have_happened
    fake.inject("PutBlob", :operation_timed_out, takes_effect: true)

    assert_raises(AzureBlob::Http::TimeoutError) { client.create_block_blob("photo.jpg", "content") }

    assert_equal "content", client.get_blob("photo.jpg")
  end

  def test_a_failed_block_stops_the_upload_before_the_commit
    fake.inject("PutBlock", :server_busy, after: 1)

    assert_raises(AzureBlob::Http::Error) { client.create_block_blob("photo.jpg", "0123456789", block_size: 4) }

    assert_equal [ "PutBlock", "PutBlock" ], fake.operations
    assert_equal false, client.blob_exist?("photo.jpg")
  end

  def test_a_failed_commit_leaves_no_blob
    fake.inject("PutBlockList", :internal_error)

    assert_raises(AzureBlob::Http::Error) { client.create_block_blob("photo.jpg", "0123456789", block_size: 4) }

    assert_equal [ "PutBlock", "PutBlock", "PutBlock", "PutBlockList" ], fake.operations
    assert_equal false, client.blob_exist?("photo.jpg")
  end

  def test_an_error_on_one_blob_leaves_the_others_alone
    fake.inject("PutBlob", :server_busy, key: "broken.jpg", times: :always)

    client.create_block_blob("photo.jpg", "content")
    assert_raises(AzureBlob::Http::Error) { client.create_block_blob("broken.jpg", "content") }

    assert_equal "content", client.get_blob("photo.jpg")
  end

  def test_any_error_code_and_status
    fake.inject("GetBlobProperties", :error, status: 403, code: "AuthorizationPermissionMismatch")

    error = assert_raises(AzureBlob::Http::ForbiddenError) { client.get_blob_properties("photo.jpg") }

    assert_equal 403, error.status
  end
end
