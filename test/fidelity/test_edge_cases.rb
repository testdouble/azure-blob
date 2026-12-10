# frozen_string_literal: true

require_relative "test_helper"

# Requests the gem can send with unusual input.
class TestEdgeCases < Fidelity::TestCase
  def test_metadata_names
    assert_same_answers do |target|
      [
        target.put_blob(blob("a.jpg"), "x", headers: { "x-ms-meta-camera_model": "Pentax" }),
        target.put_blob(blob("b.jpg"), "x", headers: { "x-ms-meta-camera-model": "Pentax" }),
        target.put_blob(blob("c.jpg"), "x", headers: { "x-ms-meta-1camera": "Pentax" }),
        target.put_blob(blob("d.jpg"), "x", headers: { "x-ms-meta-empty": "" }),
        target.head_blob(blob("d.jpg")),
      ]
    end
  end

  def test_metadata_value_with_spaces
    assert_same_answers do |target|
      target.put_blob(blob("a.jpg"), "x", headers: { "x-ms-meta-title": "  A photo  of Montreal  " })
      target.head_blob(blob("a.jpg"))
    end
  end

  def test_delete_with_snapshots_included
    assert_same_answers do |target|
      target.put_blob(blob("a.jpg"), "x")
      target.request("DELETE", blob("a.jpg"), headers: { "x-ms-delete-snapshots": "include" })
    end
  end

  def test_delete_with_a_condition
    assert_same_answers do |target|
      target.put_blob(blob("a.jpg"), "x")
      [
        target.request("DELETE", blob("a.jpg"), headers: { "If-Match": "\"0x8D000000000000\"" }),
        target.request("DELETE", blob("a.jpg"), headers: { "If-Match": "*" }),
      ]
    end
  end

  def test_put_block_without_a_block_id
    assert_same_answers do |target|
      target.request("PUT", blob("a.jpg"), query: { comp: "block" }, body: "x")
    end
  end

  def test_list_blobs_with_out_of_range_max_results
    assert_same_answers do |target|
      [
        target.request("GET", Fidelity::PRIVATE_CONTAINER, query: { restype: "container", comp: "list", prefix: "#{@prefix}/", maxresults: 0 }),
        target.request("GET", Fidelity::PRIVATE_CONTAINER, query: { restype: "container", comp: "list", prefix: "#{@prefix}/", maxresults: 5001 }),
        target.request("GET", Fidelity::PRIVATE_CONTAINER, query: { restype: "container", comp: "list", prefix: "#{@prefix}/", maxresults: "abc" }),
      ]
    end
  end

  def test_list_blobs_with_an_unknown_marker
    assert_same_answers do |target|
      target.put_blob(blob("a.jpg"), "x")
      target.request("GET", Fidelity::PRIVATE_CONTAINER, query: { restype: "container", comp: "list", prefix: "#{@prefix}/", marker: "nonsense" })
    end
  end

  def test_content_disposition_header_on_put_blob
    assert_same_answers do |target|
      target.put_blob(blob("a.jpg"), "x", headers: { "Content-Disposition": "attachment" })
      target.head_blob(blob("a.jpg"))
    end
  end

  def test_copy_over_an_existing_blob_with_if_none_match
    assert_same_answers do |target|
      target.put_blob(blob("a.jpg"), "x")
      target.put_blob(blob("b.jpg"), "y")
      target.request("PUT", blob("b.jpg"), headers: { "x-ms-copy-source": target.signed_url(blob("a.jpg")).to_s, "x-ms-requires-sync": "true", "If-None-Match": "*" })
    end
  end

  def test_long_blob_name
    assert_same_answers do |target|
      [ target.put_blob(blob("a" * 1000), "x"), target.put_blob(blob("a" * 1030), "x") ]
    end
  end

  def test_blob_names_ending_with_a_dot_or_a_slash
    assert_same_answers do |target|
      [
        target.put_blob(blob("photo."), "x"),
        target.head_blob(blob("photo")),
        target.put_blob(blob("folder/"), "x"),
        target.head_blob(blob("folder/")),
      ]
    end
  end

  def test_get_blob_of_an_append_blob_with_a_range
    assert_same_answers do |target|
      target.put_append_blob(blob("log.txt"))
      target.append_block(blob("log.txt"), "first line\n")
      target.get_blob(blob("log.txt"), headers: { "x-ms-range": "bytes=6-9" })
    end
  end

  def test_put_block_list_with_properties
    assert_same_answers do |target|
      target.put_block(blob("a.jpg"), block_id(0), "x")
      target.put_block_list(blob("a.jpg"), [ block_id(0) ], headers: {
        "x-ms-blob-content-disposition": "attachment",
        "x-ms-blob-cache-control": "no-cache",
        "x-ms-blob-content-encoding": "identity",
        "x-ms-meta-camera": "Pentax",
        "x-ms-tags": "project=azure-blob",
      })
      target.head_blob(blob("a.jpg"))
    end
  end

  def test_get_tags_of_a_blob_without_tags
    assert_same_answers do |target|
      target.put_blob(blob("a.jpg"), "x")
      [ target.request("GET", blob("a.jpg"), query: { comp: "tags" }), target.request("GET", blob("missing.jpg"), query: { comp: "tags" }) ]
    end
  end

  def test_unknown_comp
    assert_same_answers do |target|
      target.request("GET", blob("a.jpg"), query: { comp: "nonsense" })
    end
  end
end
