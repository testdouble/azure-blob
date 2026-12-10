# frozen_string_literal: true

require_relative "test_helper"

# Containers, List Blobs and List Containers.
class TestContainers < Fidelity::TestCase
  def test_create_container
    assert_same_answers do |target|
      [
        target.request("PUT", new_container_name, query: { restype: "container" }),
        target.request("PUT", new_container_name, query: { restype: "container" }),
      ]
    end
  end

  def test_container_properties
    assert_same_answers do |target|
      target.request("PUT", new_container_name, query: { restype: "container" }, headers: { "x-ms-meta-team": "storage" })
      [
        target.request("GET", new_container_name, query: { restype: "container" }),
        target.request("HEAD", new_container_name, query: { restype: "container" }),
      ]
    end
  end

  def test_missing_container_properties
    assert_same_answers do |target|
      [
        target.request("GET", new_container_name, query: { restype: "container" }),
        target.request("HEAD", new_container_name, query: { restype: "container" }),
      ]
    end
  end

  def test_public_container_properties
    assert_same_answers do |target|
      target.request("HEAD", Fidelity::PUBLIC_CONTAINER, query: { restype: "container" })
    end
  end

  def test_delete_container
    assert_same_answers do |target|
      target.request("PUT", new_container_name, query: { restype: "container" })
      [
        target.request("DELETE", new_container_name, query: { restype: "container" }),
        target.request("DELETE", "#{new_container_name}-missing", query: { restype: "container" }),
      ]
    end
  end

  def test_invalid_container_name
    assert_same_answers do |target|
      target.request("PUT", "Invalid_Name", query: { restype: "container" })
    end
  end

  def test_list_blobs
    assert_same_answers do |target|
      target.put_blob(blob("a.jpg"), "a", headers: { "Content-Type": "image/jpeg" })
      target.put_blob(blob("b.txt"), "bb")
      target.put_append_blob(blob("c.log"))
      target.request("GET", Fidelity::PRIVATE_CONTAINER, query: { restype: "container", comp: "list", prefix: "#{@prefix}/" })
    end
  end

  def test_list_blobs_in_pages
    assert_same_answers do |target|
      %w[a b c].each { |name| target.put_blob(blob(name), name) }
      first = target.request("GET", Fidelity::PRIVATE_CONTAINER, query: { restype: "container", comp: "list", prefix: "#{@prefix}/", maxresults: 2 })
      marker = REXML::Document.new(first.body).get_text("//NextMarker").to_s
      second = target.request("GET", Fidelity::PRIVATE_CONTAINER, query: { restype: "container", comp: "list", prefix: "#{@prefix}/", maxresults: 2, marker: })
      [ first, second ]
    end
  end

  def test_list_blobs_with_a_delimiter
    assert_same_answers do |target|
      [ "a.jpg", "variants/a.jpg", "variants/b.jpg", "variants/small/a.jpg" ].each { |name| target.put_blob(blob(name), "x") }
      target.request("GET", Fidelity::PRIVATE_CONTAINER, query: { restype: "container", comp: "list", prefix: "#{@prefix}/", delimiter: "/" })
    end
  end

  def test_list_blobs_with_metadata
    assert_same_answers do |target|
      target.put_blob(blob("a.jpg"), "a", headers: { "x-ms-meta-camera": "Pentax" })
      target.request("GET", Fidelity::PRIVATE_CONTAINER, query: { restype: "container", comp: "list", prefix: "#{@prefix}/", include: "metadata" })
    end
  end

  def test_list_blobs_of_a_missing_container
    assert_same_answers do |target|
      target.request("GET", new_container_name, query: { restype: "container", comp: "list" })
    end
  end

  def test_list_containers
    assert_same_answers do |target|
      target.request("PUT", new_container_name, query: { restype: "container" })
      target.request("GET", "", query: { comp: "list", prefix: new_container_name })
    end
  end
end
