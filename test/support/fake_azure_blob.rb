# frozen_string_literal: true

# A fake Azure Blob service for the tests, that can be told to fail. See test/support/fake_azure_blob/README.md.
module FakeAzureBlob
  # Azurite's well-known account, so tools set up for Azurite work with the fake too.
  ACCOUNT_NAME = "devstoreaccount1"
  ACCESS_KEY = "Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw=="

  def self.start(**options)
    Server.new(**options).start
  end
end

require_relative "fake_azure_blob/azure_error"
require_relative "fake_azure_blob/clock"
require_relative "fake_azure_blob/crc64"
require_relative "fake_azure_blob/request"
require_relative "fake_azure_blob/response"
require_relative "fake_azure_blob/storage"
require_relative "fake_azure_blob/identity"
require_relative "fake_azure_blob/authorization"
require_relative "fake_azure_blob/blob_service"
require_relative "fake_azure_blob/faults"
require_relative "fake_azure_blob/control"
require_relative "fake_azure_blob/connection"
require_relative "fake_azure_blob/server"
