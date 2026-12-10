# frozen_string_literal: true

require_relative "test_helper"

# Copy Blob From URL, Put Block From URL, Put Blob From URL and Copy Blob. The source is read through a signed URL.
class TestCopies < Fidelity::TestCase
  def test_copy_blob_from_url
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789", headers: { "Content-Type": "image/jpeg", "x-ms-meta-camera": "Pentax" })
      [
        copy_blob_from_url(target, blob("copy.jpg"), target.signed_url(blob("photo.jpg"))),
        target.head_blob(blob("copy.jpg")),
      ]
    end
  end

  def test_copy_blob_from_url_with_metadata
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789", headers: { "x-ms-meta-camera": "Pentax" })
      copy_blob_from_url(target, blob("copy.jpg"), target.signed_url(blob("photo.jpg")), headers: { "x-ms-meta-owner": "Joe" })
      target.head_blob(blob("copy.jpg"))
    end
  end

  def test_copy_blob_from_url_of_an_append_blob
    assert_same_answers do |target|
      target.put_append_blob(blob("log.txt"))
      target.append_block(blob("log.txt"), "first line\n")
      copy_blob_from_url(target, blob("copy.txt"), target.signed_url(blob("log.txt")))
    end
  end

  def test_copy_blob_from_url_of_a_missing_source
    assert_same_answers do |target|
      copy_blob_from_url(target, blob("copy.jpg"), target.signed_url(blob("missing.jpg")))
    end
  end

  def test_copy_blob_from_url_without_access_to_the_source
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      copy_blob_from_url(target, blob("copy.jpg"), target.uri(blob("photo.jpg")))
    end
  end

  def test_copy_blob_from_url_of_a_public_blob
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg", container: Fidelity::PUBLIC_CONTAINER), "0123456789")
      copy_blob_from_url(target, blob("copy.jpg"), target.uri(blob("photo.jpg", container: Fidelity::PUBLIC_CONTAINER)))
    end
  end

  def test_put_block_from_url
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      source = target.signed_url(blob("photo.jpg"))
      [
        put_block_from_url(target, blob("copy.jpg"), block_id(0), source, range: "bytes=0-3"),
        put_block_from_url(target, blob("copy.jpg"), block_id(1), source, range: "bytes=4-9"),
        target.put_block_list(blob("copy.jpg"), [ block_id(0), block_id(1) ]),
        target.get_blob(blob("copy.jpg")),
      ]
    end
  end

  def test_put_block_from_url_without_a_range
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      put_block_from_url(target, blob("copy.jpg"), block_id(0), target.signed_url(blob("photo.jpg")))
    end
  end

  def test_put_block_from_url_of_an_append_blob
    assert_same_answers do |target|
      target.put_append_blob(blob("log.txt"))
      target.append_block(blob("log.txt"), "first line\n")
      put_block_from_url(target, blob("copy.txt"), block_id(0), target.signed_url(blob("log.txt")), range: "bytes=0-10")
    end
  end

  def test_put_block_from_url_with_a_range_past_the_end
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      [
        put_block_from_url(target, blob("copy.jpg"), block_id(0), target.signed_url(blob("photo.jpg")), range: "bytes=5-20"),
        put_block_from_url(target, blob("copy.jpg"), block_id(1), target.signed_url(blob("photo.jpg")), range: "bytes=20-30"),
      ]
    end
  end

  def test_put_block_from_url_of_a_missing_source
    assert_same_answers do |target|
      put_block_from_url(target, blob("copy.jpg"), block_id(0), target.signed_url(blob("missing.jpg")), range: "bytes=0-3")
    end
  end

  def test_put_blob_from_url
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789", headers: { "Content-Type": "image/jpeg", "x-ms-meta-camera": "Pentax" })
      [
        target.request("PUT", blob("copy.jpg"), headers: { "x-ms-blob-type": "BlockBlob", "x-ms-copy-source": target.signed_url(blob("photo.jpg")).to_s }),
        target.head_blob(blob("copy.jpg")),
      ]
    end
  end

  def test_copy_blob
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789", headers: { "Content-Type": "image/jpeg" })
      response = target.request("PUT", blob("copy.jpg"), headers: { "x-ms-copy-source": target.signed_url(blob("photo.jpg")).to_s })
      sleep 1 if target.azure?
      [ response, target.head_blob(blob("copy.jpg")) ]
    end
  end

  private

  def copy_blob_from_url(target, path, source, headers: {})
    target.request("PUT", path, headers: { "x-ms-copy-source": source.to_s, "x-ms-requires-sync": "true" }.merge(headers))
  end

  def put_block_from_url(target, path, block_id, source, range: nil)
    target.request("PUT", path, query: { comp: "block", blockid: block_id }, headers: { "x-ms-copy-source": source.to_s, "x-ms-source-range": range })
  end
end
