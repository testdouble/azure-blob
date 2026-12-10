# frozen_string_literal: true

require_relative "test_helper"

# Put Block, Put Block List and Get Block List.
class TestBlocks < Fidelity::TestCase
  def test_put_block_and_commit
    assert_same_answers do |target|
      [
        target.put_block(blob("photo.jpg"), block_id(0), "01234"),
        target.put_block(blob("photo.jpg"), block_id(1), "56789"),
        target.put_block_list(blob("photo.jpg"), [ block_id(0), block_id(1) ], headers: { "x-ms-blob-content-type": "image/jpeg" }),
        target.get_blob(blob("photo.jpg")),
      ]
    end
  end

  def test_get_block_list
    assert_same_answers do |target|
      target.put_block(blob("photo.jpg"), block_id(0), "01234")
      target.put_block(blob("photo.jpg"), block_id(1), "56789")
      uncommitted = target.request("GET", blob("photo.jpg"), query: { comp: "blocklist", blocklisttype: "all" })
      target.put_block_list(blob("photo.jpg"), [ block_id(0), block_id(1) ])
      committed = target.request("GET", blob("photo.jpg"), query: { comp: "blocklist" })
      [ uncommitted, committed ]
    end
  end

  def test_get_block_list_of_a_missing_blob
    assert_same_answers do |target|
      target.request("GET", blob("missing.jpg"), query: { comp: "blocklist", blocklisttype: "all" })
    end
  end

  def test_commit_an_unknown_block
    assert_same_answers do |target|
      target.put_block(blob("photo.jpg"), block_id(0), "01234")
      target.put_block_list(blob("photo.jpg"), [ block_id(0), block_id(7) ])
    end
  end

  def test_commit_no_blocks
    assert_same_answers do |target|
      [ target.put_block_list(blob("empty.jpg"), []), target.head_blob(blob("empty.jpg")) ]
    end
  end

  def test_block_list_md5_is_stored_without_a_check
    assert_same_answers do |target|
      target.put_block(blob("photo.jpg"), block_id(0), "01234")
      [
        target.put_block_list(blob("photo.jpg"), [ block_id(0) ], headers: { "x-ms-blob-content-md5": Digest::MD5.base64digest("not the content") }),
        target.head_blob(blob("photo.jpg")),
      ]
    end
  end

  def test_block_ids_of_different_lengths
    assert_same_answers do |target|
      [
        target.put_block(blob("photo.jpg"), Base64.strict_encode64("1"), "01234"),
        target.put_block(blob("photo.jpg"), Base64.strict_encode64("22"), "56789"),
      ]
    end
  end

  def test_block_id_that_is_not_base64
    assert_same_answers do |target|
      target.put_block(blob("photo.jpg"), "not base64!", "01234")
    end
  end

  def test_block_with_a_wrong_md5
    assert_same_answers do |target|
      target.request("PUT", blob("photo.jpg"), query: { comp: "block", blockid: block_id(0) }, headers: { "Content-MD5": Digest::MD5.base64digest("wrong") }, body: "01234")
    end
  end

  def test_commit_replaces_the_blob_and_keeps_the_committed_blocks
    assert_same_answers do |target|
      target.put_block(blob("photo.jpg"), block_id(0), "01234")
      target.put_block(blob("photo.jpg"), block_id(1), "56789")
      target.put_block_list(blob("photo.jpg"), [ block_id(0), block_id(1) ])
      target.put_block(blob("photo.jpg"), block_id(2), "abcde")
      body = %(<?xml version="1.0" encoding="utf-8"?><BlockList><Committed>#{block_id(1)}</Committed><Uncommitted>#{block_id(2)}</Uncommitted></BlockList>)
      [
        target.request("PUT", blob("photo.jpg"), query: { comp: "blocklist" }, body:),
        target.get_blob(blob("photo.jpg")),
        target.request("GET", blob("photo.jpg"), query: { comp: "blocklist", blocklisttype: "all" }),
      ]
    end
  end

  def test_put_block_on_an_append_blob
    assert_same_answers do |target|
      target.put_append_blob(blob("log.txt"))
      [
        target.put_block(blob("log.txt"), block_id(0), "01234"),
        target.put_block_list(blob("log.txt"), [ block_id(0) ]),
      ]
    end
  end

  def test_put_blob_drops_uncommitted_blocks
    assert_same_answers do |target|
      target.put_block(blob("photo.jpg"), block_id(0), "01234")
      target.put_blob(blob("photo.jpg"), "0123456789")
      target.request("GET", blob("photo.jpg"), query: { comp: "blocklist", blocklisttype: "all" })
    end
  end

  def test_invalid_block_list_xml
    assert_same_answers do |target|
      target.request("PUT", blob("photo.jpg"), query: { comp: "blocklist" }, body: "<BlockList><Latest>")
    end
  end
end
