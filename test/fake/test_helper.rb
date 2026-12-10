# frozen_string_literal: true

# The fault tests run the gem against a fake Azure Blob service started here, in the test process,
# so each test can tell the fake what goes wrong next. They need no Azure account.
require_relative "../support/fake_azure_blob"

FAKE_AZURE_BLOB = FakeAzureBlob.start(containers: { "private" => nil, "public" => "blob" })

# The gem reads the managed identity endpoint when it loads, so it has to be set before.
ENV["IDENTITY_ENDPOINT"] = FAKE_AZURE_BLOB.identity_endpoint
ENV["IDENTITY_HEADER"] = FAKE_AZURE_BLOB.identity.header

$LOAD_PATH.unshift File.expand_path("../../lib", __dir__)
require "azure_blob"
require "net/http/persistent"

require "minitest/autorun"

Minitest.after_run { FAKE_AZURE_BLOB.stop }

class FakeTestCase < Minitest::Test
  # Each test starts with empty containers and no faults.
  def setup
    fake.reset
  end

  def fake
    FAKE_AZURE_BLOB
  end

  # A client of the "private" container, with a Shared Key and one connection per request.
  def client(**options)
    AzureBlob::Client.new(
      account_name: fake.account_name,
      access_key: fake.access_key,
      host: fake.url,
      container: "private",
      persistent_connections: false,
      **options,
    )
  end

  # A client of the "private" container that signs in with Entra ID. The fake hands out the tokens.
  def entra_id_client
    AzureBlob::Client.new(
      account_name: fake.account_name,
      principal_id: FakeAzureBlob::Identity::DEFAULT_PRINCIPAL_ID,
      host: fake.url,
      container: "private",
      persistent_connections: false,
    )
  end
end
