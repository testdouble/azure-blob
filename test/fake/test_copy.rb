# frozen_string_literal: true

require_relative "test_helper"

# copy_blob sends one Copy Blob From URL, and copies block by block when Azure refuses it with 409.
class TestCopy < FakeTestCase
  def test_a_block_blob_is_copied_in_one_request
    client.create_block_blob("photo.jpg", "0123456789")

    client.copy_blob("copy.jpg", "photo.jpg")

    assert_equal [ "PutBlob", "CopyBlobFromUrl" ], fake.operations
    assert_equal "0123456789", client.get_blob("copy.jpg")
  end

  # Azure copies at most 256 MiB with Copy Blob From URL. The fake lowers the limit to 10 bytes.
  def test_a_blob_over_the_copy_limit_is_copied_block_by_block
    fake.limits[:copy_blob_from_url_max_size] = 10
    client.create_block_blob("photo.jpg", "0123456789abcdefghij", content_type: "image/jpeg")

    client.copy_blob("copy.jpg", "photo.jpg", block_size: 8)

    assert_equal [ "PutBlob", "CopyBlobFromUrl", "GetBlobProperties", "PutBlockFromUrl", "PutBlockFromUrl", "PutBlockFromUrl", "PutBlockList" ], fake.operations
    assert_equal "0123456789abcdefghij", client.get_blob("copy.jpg")
    assert_equal "image/jpeg", client.get_blob_properties("copy.jpg").content_type
  end

  def test_an_append_blob_is_copied_block_by_block
    client.create_append_blob("log.txt")
    client.append_blob_block("log.txt", "first line\n")
    client.append_blob_block("log.txt", "second line\n")

    client.copy_blob("copy.txt", "log.txt")

    assert_equal [ "PutBlob", "AppendBlock", "AppendBlock", "CopyBlobFromUrl", "GetBlobProperties", "PutBlockFromUrl", "PutBlockList" ], fake.operations
    assert_equal "first line\nsecond line\n", client.get_blob("copy.txt")
    assert_equal "BlockBlob", client.get_blob_properties("copy.txt").blob_type
  end

  def test_a_failed_block_stops_the_copy_before_the_commit
    fake.limits[:copy_blob_from_url_max_size] = 10
    client.create_block_blob("photo.jpg", "0123456789abcdefghij")
    fake.inject("PutBlockFromUrl", :server_busy, after: 1)

    error = assert_raises(AzureBlob::Http::Error) { client.copy_blob("copy.jpg", "photo.jpg", block_size: 8) }

    assert_equal 503, error.status
    assert_equal [ "PutBlob", "CopyBlobFromUrl", "GetBlobProperties", "PutBlockFromUrl", "PutBlockFromUrl" ], fake.operations
    assert_equal false, client.blob_exist?("copy.jpg")
  end

  def test_an_error_other_than_409_is_not_copied_block_by_block
    client.create_block_blob("photo.jpg", "0123456789")
    fake.inject("CopyBlobFromUrl", :server_busy)

    error = assert_raises(AzureBlob::Http::Error) { client.copy_blob("copy.jpg", "photo.jpg") }

    assert_equal 503, error.status
    assert_equal [ "PutBlob", "CopyBlobFromUrl" ], fake.operations
  end

  def test_a_missing_source_raises_not_found
    error = assert_raises(AzureBlob::Http::FileNotFoundError) { client.copy_blob("copy.jpg", "missing.jpg") }

    assert_equal "CannotVerifyCopySource", error.code
  end
end
