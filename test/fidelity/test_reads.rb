# frozen_string_literal: true

require_relative "test_helper"

# Ranges and conditions on reads and writes.
class TestReads < Fidelity::TestCase
  def test_range
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      [
        target.get_blob(blob("photo.jpg"), headers: { "x-ms-range": "bytes=0-4" }),
        target.get_blob(blob("photo.jpg"), headers: { "x-ms-range": "bytes=5-" }),
        target.get_blob(blob("photo.jpg"), headers: { "x-ms-range": "bytes=8-20" }),
        target.get_blob(blob("photo.jpg"), headers: { "x-ms-range": "bytes=9-9" }),
      ]
    end
  end

  def test_range_past_the_end
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      [
        target.get_blob(blob("photo.jpg"), headers: { "x-ms-range": "bytes=10-" }),
        target.get_blob(blob("photo.jpg"), headers: { "x-ms-range": "bytes=20-30" }),
      ]
    end
  end

  def test_range_of_an_empty_blob
    assert_same_answers do |target|
      target.put_blob(blob("empty.txt"), "")
      target.get_blob(blob("empty.txt"), headers: { "x-ms-range": "bytes=0-" })
    end
  end

  def test_backwards_range
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      target.get_blob(blob("photo.jpg"), headers: { "x-ms-range": "bytes=5-2" })
    end
  end

  def test_range_header
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      target.get_blob(blob("photo.jpg"), headers: { Range: "bytes=2-3" })
    end
  end

  def test_range_with_content_md5
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      target.get_blob(blob("photo.jpg"), headers: { "x-ms-range": "bytes=0-4", "x-ms-range-get-content-md5": "true" })
    end
  end

  def test_if_match
    assert_same_answers do |target|
      etag = target.put_blob(blob("photo.jpg"), "0123456789")["etag"]
      [
        target.get_blob(blob("photo.jpg"), headers: { "If-Match": etag }),
        target.get_blob(blob("photo.jpg"), headers: { "If-Match": "\"0x8D000000000000\"" }),
      ]
    end
  end

  def test_if_none_match
    assert_same_answers do |target|
      etag = target.put_blob(blob("photo.jpg"), "0123456789")["etag"]
      [
        target.get_blob(blob("photo.jpg"), headers: { "If-None-Match": etag }),
        target.head_blob(blob("photo.jpg"), headers: { "If-None-Match": etag }),
        target.put_blob(blob("photo.jpg"), "again", headers: { "If-None-Match": "*" }),
        target.put_blob(blob("new.jpg"), "new", headers: { "If-None-Match": "*" }),
      ]
    end
  end

  def test_if_modified_since
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      [
        target.get_blob(blob("photo.jpg"), headers: { "If-Modified-Since": (Time.now + 3600).httpdate }),
        target.get_blob(blob("photo.jpg"), headers: { "If-Modified-Since": (Time.now - 3600).httpdate }),
        target.put_blob(blob("photo.jpg"), "again", headers: { "If-Modified-Since": (Time.now + 3600).httpdate }),
      ]
    end
  end

  def test_if_unmodified_since
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      [
        target.put_blob(blob("photo.jpg"), "again", headers: { "If-Unmodified-Since": (Time.now - 3600).httpdate }),
        target.put_blob(blob("photo.jpg"), "again", headers: { "If-Unmodified-Since": (Time.now + 3600).httpdate }),
      ]
    end
  end

  def test_if_match_on_a_missing_blob
    assert_same_answers do |target|
      [
        target.put_blob(blob("missing.jpg"), "new", headers: { "If-Match": "*" }),
        target.get_blob(blob("missing.jpg"), headers: { "If-Match": "*" }),
      ]
    end
  end

  def test_timeout_values
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      [ "30", "1", "0", "-1", "abc", "1.5" ].map do |timeout|
        target.request("GET", blob("photo.jpg"), query: { timeout: })
      end
    end
  end
end
