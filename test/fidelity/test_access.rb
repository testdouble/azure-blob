# frozen_string_literal: true

require_relative "test_helper"

# Shared Key, anonymous access to public containers, signed URLs and tags.
class TestAccess < Fidelity::TestCase
  def test_wrong_signature
    assert_same_answers do |target|
      target.request("GET", blob("photo.jpg"), headers: { Authorization: "SharedKey #{target.account_name}:#{Base64.strict_encode64("x" * 32)}" }, auth: :none)
    end
  end

  def test_old_date
    assert_same_answers do |target|
      target.request("GET", blob("photo.jpg"), headers: { "x-ms-date": (Time.now - 3600).httpdate })
    end
  end

  def test_anonymous_read_of_a_private_blob
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      [ target.request("GET", blob("photo.jpg"), auth: :none), target.request("HEAD", blob("photo.jpg"), auth: :none) ]
    end
  end

  def test_anonymous_access_to_a_public_container
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg", container: Fidelity::PUBLIC_CONTAINER), "0123456789")
      [
        target.request("GET", blob("photo.jpg", container: Fidelity::PUBLIC_CONTAINER), auth: :none),
        target.request("HEAD", blob("photo.jpg", container: Fidelity::PUBLIC_CONTAINER), auth: :none),
        target.request("GET", blob("missing.jpg", container: Fidelity::PUBLIC_CONTAINER), auth: :none),
        target.request("PUT", blob("other.jpg", container: Fidelity::PUBLIC_CONTAINER), headers: { "x-ms-blob-type": "BlockBlob" }, body: "x", auth: :none),
        target.request("GET", Fidelity::PUBLIC_CONTAINER, query: { restype: "container", comp: "list" }, auth: :none),
      ]
    end
  end

  def test_signed_url
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789", headers: { "Content-Type": "image/jpeg" })
      [
        target.get(target.signed_url(blob("photo.jpg"))),
        target.get(target.signed_url(blob("photo.jpg"), content_type: "text/plain", content_disposition: "attachment; filename=\"a.txt\"")),
      ]
    end
  end

  def test_expired_signed_url
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      target.get(target.signed_url(blob("photo.jpg"), expiry: Time.now - 60))
    end
  end

  def test_signed_url_with_a_wrong_signature
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789")
      uri = target.signed_url(blob("photo.jpg"))
      uri.query = uri.query.sub(/sig=[^&]+/, "sig=#{CGI.escape(Base64.strict_encode64("x" * 32))}")
      target.get(uri)
    end
  end

  def test_signed_url_used_for_a_write
    assert_same_answers do |target|
      uri = target.signed_url(blob("photo.jpg"), permissions: "r")
      request = Net::HTTP::Put.new(uri, "x-ms-blob-type" => "BlockBlob", "x-ms-version" => AzureBlob::API_VERSION, "Content-Type" => "")
      request.body = "0123456789"
      Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == "https") { |http| http.request(request) }
    end
  end

  def test_signed_url_for_a_write
    assert_same_answers do |target|
      uri = target.signed_url(blob("photo.jpg"), permissions: "cw")
      target.created_blobs << blob("photo.jpg")
      request = Net::HTTP::Put.new(uri, "x-ms-blob-type" => "BlockBlob", "x-ms-version" => AzureBlob::API_VERSION, "Content-Type" => "image/jpeg")
      request.body = "0123456789"
      [ Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == "https") { |http| http.request(request) }, target.head_blob(blob("photo.jpg")) ]
    end
  end

  def test_user_delegation_key_with_a_shared_key
    assert_same_answers do |target|
      start = Time.now.utc.iso8601
      expiry = (Time.now + 3600).utc.iso8601
      body = %(<?xml version="1.0" encoding="utf-8"?><KeyInfo><Start>#{start}</Start><Expiry>#{expiry}</Expiry></KeyInfo>)
      target.request("POST", "", query: { restype: "service", comp: "userdelegationkey" }, body:)
    end
  end

  def test_tags
    assert_same_answers do |target|
      target.put_blob(blob("photo.jpg"), "0123456789", headers: { "x-ms-tags": "project=azure-blob&team=storage" })
      body = %(<?xml version="1.0" encoding="utf-8"?><Tags><TagSet><Tag><Key>project</Key><Value>other</Value></Tag></TagSet></Tags>)
      [
        target.request("GET", blob("photo.jpg"), query: { comp: "tags" }),
        target.head_blob(blob("photo.jpg")),
        target.request("PUT", blob("photo.jpg"), query: { comp: "tags" }, body:),
        target.request("GET", blob("photo.jpg"), query: { comp: "tags" }),
      ]
    end
  end

  def test_tags_with_encoded_characters
    assert_same_answers do |target|
      [
        target.put_blob(blob("a.jpg"), "x", headers: { "x-ms-tags": "name=a%20b&plus=a+b" }),
        target.request("GET", blob("a.jpg"), query: { comp: "tags" }),
        target.put_blob(blob("b.jpg"), "x", headers: { "x-ms-tags": "name=a b" }),
        target.put_blob(blob("c.jpg"), "x", headers: { "x-ms-tags": "bad=a!b" }),
      ]
    end
  end

  # The gem joins the tags without encoding them, so a value with & or = changes the tags.
  def test_tags_with_ampersands_and_equal_signs
    assert_same_answers do |target|
      [
        target.put_blob(blob("a.jpg"), "x", headers: { "x-ms-tags": "q=a&b=c" }),
        target.request("GET", blob("a.jpg"), query: { comp: "tags" }),
        target.put_blob(blob("b.jpg"), "x", headers: { "x-ms-tags": "q=a=b" }),
        target.request("GET", blob("b.jpg"), query: { comp: "tags" }),
        target.put_blob(blob("c.jpg"), "x", headers: { "x-ms-tags": "q=a&b" }),
        target.put_blob(blob("d.jpg"), "x", headers: { "x-ms-tags": "q=a%3Db&%71q=%20" }),
        target.request("GET", blob("d.jpg"), query: { comp: "tags" }),
        target.put_blob(blob("e.jpg"), "x", headers: { "x-ms-tags": "=a" }),
        target.put_blob(blob("f.jpg"), "x", headers: { "x-ms-tags": "q=a&q=b" }),
        target.put_blob(blob("g.jpg"), "x", headers: { "x-ms-tags": "q=a&" }),
      ]
    end
  end

  def test_set_blob_tags_sorts_the_names
    assert_same_answers do |target|
      target.put_blob(blob("a.jpg"), "x")
      sorted = %(<?xml version="1.0" encoding="utf-8"?><Tags><TagSet><Tag><Key>z</Key><Value>1</Value></Tag><Tag><Key>M</Key><Value>2</Value></Tag><Tag><Key>a</Key><Value>3</Value></Tag></TagSet></Tags>)
      duplicate = %(<?xml version="1.0" encoding="utf-8"?><Tags><TagSet><Tag><Key>a</Key><Value>1</Value></Tag><Tag><Key>a</Key><Value>2</Value></Tag></TagSet></Tags>)
      [
        target.request("PUT", blob("a.jpg"), query: { comp: "tags" }, body: sorted),
        target.request("GET", blob("a.jpg"), query: { comp: "tags" }),
        target.request("PUT", blob("a.jpg"), query: { comp: "tags" }, body: duplicate),
      ]
    end
  end
end
