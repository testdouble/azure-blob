# frozen_string_literal: true

require_relative "test_helper"
require "securerandom"

class TestAccount < TestCase
  attr_reader :account

  def setup
    @account_name = ENV["AZURE_ACCOUNT_NAME"]
    @access_key = ENV["AZURE_ACCESS_KEY"]
    @container = ENV["AZURE_PRIVATE_CONTAINER"]
    @public_container = ENV["AZURE_PUBLIC_CONTAINER"]
    @account = AzureBlob::Account.new(
      account_name: @account_name,
      access_key: @access_key,
      principal_id: ENV["AZURE_PRINCIPAL_ID"],
      use_managed_identities: ENV["USE_MANAGED_IDENTITIES"] == "true",
      host: ENV["STORAGE_BLOB_HOST"],
      persistent_connections: ENV["PERSISTENT_CONNECTIONS"] == "true",
    )
    @prefix = "test-account-#{SecureRandom.hex(8)}"
    @new_containers = [ "#{@prefix}-1", "#{@prefix}-2" ]
  end

  def teardown
    @new_containers.each do |name|
      account.container(name).delete_container
    rescue AzureBlob::Http::FileNotFoundError
    end
  end

  def test_without_credentials
    assert_raises(AzureBlob::Error) do
      AzureBlob::Account.new(account_name: @account_name)
    end

    AzureBlob::Account.new(account_name: @account_name, lazy: true)
  end

  def test_list_containers
    containers = account.list_containers.to_a

    assert_includes containers, @container
    assert_includes containers, @public_container
  end

  def test_list_containers_with_prefix
    @new_containers.each { |name| account.container(name).create_container }

    containers = account.list_containers(prefix: @prefix).to_a

    assert_match_content @new_containers, containers
  end

  def test_list_containers_with_pages
    @new_containers.each { |name| account.container(name).create_container }

    containers = account.list_containers(prefix: @prefix, max_results: 1).to_a

    assert_match_content @new_containers, containers
  end

  def test_client_ignores_an_account_option_that_is_not_an_account
    client = AzureBlob::Client.new(
      account_name: @account_name,
      access_key: @access_key,
      container: @container,
      principal_id: ENV["AZURE_PRINCIPAL_ID"],
      use_managed_identities: ENV["USE_MANAGED_IDENTITIES"] == "true",
      host: ENV["STORAGE_BLOB_HOST"],
      persistent_connections: ENV["PERSISTENT_CONNECTIONS"] == "true",
      account: "account",
    )

    assert client.get_container_properties.present?
  end

  def test_container
    client = account.container(@container)
    key = "test-account-#{SecureRandom.uuid}"

    client.create_block_blob(key, "Hello world!")
    assert_equal "Hello world!", client.get_blob(key)

    client.delete_blob(key)
  end
end
