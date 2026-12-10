# frozen_string_literal: true

require_relative "test_helper"

# Entra ID: the managed identity endpoint, or the user delegation key request, fails.
class TestIdentityFaults < FakeTestCase
  def test_a_token_is_fetched_from_the_identity_endpoint
    entra_id_client.create_block_blob("photo.jpg", "content")

    assert_equal [ "GetToken", "PutBlob" ], fake.operations
    assert_equal "content", client.get_blob("photo.jpg")
  end

  # The gem waits 2 seconds before it asks for the token again.
  def test_a_throttled_token_request_is_retried
    fake.inject("GetToken", :error, status: 429, code: "TooManyRequests")

    entra_id_client.create_block_blob("photo.jpg", "content")

    assert_equal [ "GetToken", "GetToken", "PutBlob" ], fake.operations
  end

  def test_a_refused_token_request_raises
    fake.inject("GetToken", :error, status: 400, code: "InvalidRequest", times: :always)

    error = assert_raises(AzureBlob::Http::Error) { entra_id_client.create_block_blob("photo.jpg", "content") }

    assert_equal 400, error.status
    assert_equal [ "GetToken" ], fake.operations
  end

  def test_a_failed_user_delegation_key_request_raises
    fake.inject("GetUserDelegationKey", :server_busy)

    error = assert_raises(AzureBlob::Http::Error) do
      entra_id_client.signed_uri("photo.jpg", permissions: "r", expiry: (Time.now + 60).utc.iso8601)
    end

    assert_equal 503, error.status
    assert_equal [ "GetToken", "GetUserDelegationKey" ], fake.operations
  end

  def test_a_signed_uri_reads_the_blob_until_it_expires
    client.create_block_blob("photo.jpg", "content")
    uri = entra_id_client.signed_uri("photo.jpg", permissions: "r", expiry: (Time.now + 60).utc.iso8601)

    assert_equal "200", Net::HTTP.get_response(uri).code

    fake.travel(120)
    response = Net::HTTP.get_response(uri)

    assert_equal "403", response.code
    assert_equal "AuthenticationFailed", response["x-ms-error-code"]
  end
end
