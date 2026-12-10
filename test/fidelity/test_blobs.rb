# frozen_string_literal: true

require_relative "test_helper"

# Put Blob, Get Blob, Get Blob Properties and Delete Blob.
class TestBlobs < Fidelity::TestCase
  def test_put_blob
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
    end
  end

  def test_get_blob
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      target.get_blob(blob("photo.jpg"))
    end
  end

  def test_get_blob_properties
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      target.head_blob(blob("photo.jpg"))
    end
  end

  def test_properties_and_metadata
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789", headers: {
        "Content-Type": "image/jpeg",
        "x-ms-blob-content-disposition": "attachment; filename=\"photo.jpg\"",
        "x-ms-blob-cache-control": "public, max-age=3600",
        "x-ms-blob-content-language": "fr-CA",
        "x-ms-meta-Owner": "Joe",
        "x-ms-meta-camera": "Pentax",
      })
      target.head_blob(blob("photo.jpg"))
    end
  end

  def test_x_ms_blob_content_type_wins_over_content_type
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789", headers: { "Content-Type": "text/plain", "x-ms-blob-content-type": "image/jpeg" })
      target.head_blob(blob("photo.jpg"))
    end
  end

  def test_standard_headers_on_put_blob
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789", headers: { "Cache-Control": "no-cache", "Content-Language": "en", "Content-Encoding": "gzip" })
      target.head_blob(blob("photo.jpg"))
    end
  end

  def test_empty_blob
    assert_same_answers do |target|
      [ target.put_blob(blob("empty.txt"), ""), target.get_blob(blob("empty.txt")) ]
    end
  end

  def test_content_md5_mismatch
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789", headers: { "Content-MD5": Digest::MD5.base64digest("something else") })
    end
  end

  def test_x_ms_blob_content_md5_mismatch
    assert_same_answers do |target|
      [
        target.put_blob(blob("photo.jpg"), "0123456789", headers: { "x-ms-blob-content-md5": Digest::MD5.base64digest("something else") }),
        target.head_blob(blob("photo.jpg")),
      ]
    end
  end

  def test_missing_blob_type
    assert_same_answers do |target|
      target.request("PUT", blob("photo.jpg"), body: "0123456789")
    end
  end

  def test_unknown_blob_type
    assert_same_answers do |target|
      target.request("PUT", blob("photo.jpg"), headers: { "x-ms-blob-type": "FancyBlob" }, body: "0123456789")
    end
  end

  def test_get_missing_blob
    assert_same_answers do |target|
      target.get_blob(blob("missing.jpg"))
    end
  end

  def test_head_missing_blob
    assert_same_answers do |target|
      target.head_blob(blob("missing.jpg"))
    end
  end

  def test_get_blob_in_missing_container
    assert_same_answers do |target|
      target.get_blob("missing-container-#{@prefix.split("/").last}/photo.jpg")
    end
  end

  def test_delete_blob
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      [ target.request("DELETE", blob("photo.jpg")), target.head_blob(blob("photo.jpg")) ]
    end
  end

  def test_delete_missing_blob
    assert_same_answers do |target|
      target.request("DELETE", blob("missing.jpg"))
    end
  end

  def test_overwrite_keeps_the_creation_time_and_changes_the_etag
    assert_same_answers do |target|
      first = target.put_blob(blob("photo.jpg"), "first")
      second = target.put_blob(blob("photo.jpg"), "second")
      properties = target.head_blob(blob("photo.jpg"))
      [ first["etag"] == second["etag"], properties["etag"] == second["etag"], properties["x-ms-creation-time"] == first["last-modified"] ]
    end
  end

  # A blob name with characters that need escaping in the URL and in the signature.
  def test_special_characters_in_the_name
    name = "photo ?#&<>\"'%+\\ é.jpg"
    escaped = URI::RFC2396_PARSER.escape(name, /[^A-Za-z0-9\-._~\/]/)

    assert_same_answers do |target|
      [ target.put_blob(blob(escaped), "0123456789"), target.get_blob(blob(escaped)) ]
    end
  end
end
