# frozen_string_literal: true

require_relative "test_helper"

# Append blobs and Append Block.
class TestAppendBlobs < Fidelity::TestCase
  def test_create_and_append
    assert_same_answers do |target|
      [
        target.put_append_blob(blob("log.txt"), headers: { "Content-Type": "text/plain" }),
        target.append_block(blob("log.txt"), "first line\n"),
        target.append_block(blob("log.txt"), "second line\n"),
        target.get_blob(blob("log.txt")),
        target.head_blob(blob("log.txt")),
      ]
    end
  end

  def test_append_with_content_md5
    assert_same_answers do |target|
      target.put_append_blob(blob("log.txt"))
      [
        target.append_block(blob("log.txt"), "first line\n", headers: { "Content-MD5": Digest::MD5.base64digest("first line\n") }),
        target.append_block(blob("log.txt"), "second line\n", headers: { "Content-MD5": Digest::MD5.base64digest("wrong") }),
      ]
    end
  end

  def test_append_position
    assert_same_answers do |target|
      target.put_append_blob(blob("log.txt"))
      target.append_block(blob("log.txt"), "first line\n")
      [
        target.append_block(blob("log.txt"), "again\n", headers: { "x-ms-blob-condition-appendpos": "0" }),
        target.append_block(blob("log.txt"), "second line\n", headers: { "x-ms-blob-condition-appendpos": "11" }),
      ]
    end
  end

  def test_max_size
    assert_same_answers do |target|
      target.put_append_blob(blob("log.txt"))
      [
        target.append_block(blob("log.txt"), "0123456789", headers: { "x-ms-blob-condition-maxsize": "5" }),
        target.append_block(blob("log.txt"), "0123456789", headers: { "x-ms-blob-condition-maxsize": "10" }),
      ]
    end
  end

  def test_append_to_a_block_blob
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      target.append_block(blob("photo.jpg"), "more")
    end
  end

  def test_append_to_a_missing_blob
    assert_same_answers do |target|
      target.append_block(blob("missing.txt"), "more")
    end
  end

  def test_append_blob_with_a_body
    assert_same_answers do |target|
      target.request("PUT", blob("log.txt"), headers: { "x-ms-blob-type": "AppendBlob" }, body: "not allowed")
    end
  end

  def test_put_blob_over_an_append_blob
    assert_same_answers do |target|
      target.put_append_blob(blob("log.txt"))
      target.append_block(blob("log.txt"), "first line\n")
      [ target.put_blob(blob("log.txt"), "now a block blob"), target.head_blob(blob("log.txt")) ]
    end
  end

  def test_empty_append_block
    assert_same_answers do |target|
      target.put_append_blob(blob("log.txt"))
      target.append_block(blob("log.txt"), "")
    end
  end
end
