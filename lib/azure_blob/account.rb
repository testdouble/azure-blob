# frozen_string_literal: true

require_relative "container_list"
require_relative "http"
require_relative "shared_key_signer"
require_relative "entra_id_signer"

module AzureBlob
  # AzureBlob Account class. Lists the containers of a storage account
  # and gives a Client for each of them.
  class Account
    def initialize(account_name:, access_key: nil, principal_id: nil, host: nil, **options)
      @account_name = account_name
      @host = host
      @cloud_regions = options[:cloud_regions]&.to_sym || :global
      @access_key = access_key
      @principal_id = principal_id
      @use_managed_identities = options[:use_managed_identities]
      @delegation_key_expiration = options[:delegation_key_expiration]
      @connection_pool = build_connection_pool(options[:connection_pool], persistent_connections: options[:persistent_connections])
      signer unless options[:lazy]
    end

    # Returns a ContainerList containing the names of the containers in the account
    #
    # Calls to {List Containers}[https://learn.microsoft.com/en-us/rest/api/storageservices/list-containers2]
    #
    # Options:
    # [+:prefix+]
    #   Prefix of the containers to be listed. Defaults to listing every container in the account.
    # [+:max_results+]
    #   Maximum number of results to return per page.
    def list_containers(options = {})
      uri = generate_uri("")
      query = {
        comp: "list",
        prefix: options[:prefix],
      }
      query[:maxresults] = options[:max_results] if options[:max_results]
      query[:timeout] = options[:timeout] if options[:timeout]

      fetcher = ->(marker) do
        query[:marker] = marker
        query.reject! { |key, value| value.to_s.empty? }
        uri.query = URI.encode_www_form(**query)
        Http.new(uri, signer:, connection_pool:).get
      end

      ContainerList.new(fetcher)
    end

    # Returns a Client for the container. Takes the name of the container.
    #
    # The client uses the credentials and the connections of the account.
    def container(name)
      Client.new(account: self, container: name)
    end

    # Return a URI object to a resource in the account. Takes a path.
    #
    # Example: +generate_uri("#{container}/#{key}")+
    def generate_uri(path)
      # https://github.com/Azure/azure-storage-ruby/blob/master/common/lib/azure/storage/common/service/storage_service.rb#L191-L201
      encoded_path = CGI.escape(path.encode("UTF-8"))
      encoded_path = encoded_path.gsub(/%2F/, "/")
      encoded_path = encoded_path.gsub(/%5C/, "/")
      encoded_path = encoded_path.gsub(/\+/, "%20")
      URI.parse(File.join(host, encoded_path))
    end

    def signer # :nodoc:
      @signer ||=
        begin
          no_access_key = access_key.nil? || access_key&.empty?
          using_managed_identities = no_access_key && !principal_id.nil? || use_managed_identities

          if !using_managed_identities && no_access_key
            raise AzureBlob::Error.new(
              "`access_key` cannot be empty. To use managed identities instead, pass a `principal_id` or set `use_managed_identities` to true."
            )
          end

          using_managed_identities ?
            AzureBlob::EntraIdSigner.new(account_name:, host:, principal_id:, delegation_key_expiration:) :
            AzureBlob::SharedKeySigner.new(account_name:, access_key:, host:)
        end
    end

    attr_reader :connection_pool # :nodoc:

  private

    def host
      @host ||= "https://#{account_name}.blob.#{CLOUD_REGIONS_SUFFIX[cloud_regions]}"
    end

    # Uses connection_pool when it is set: an object, a class or the name of a class.
    # Otherwise uses persistent connections when net-http-persistent is available.
    # Falls back to one connection per request when it is not, or when persistent_connections is false.
    def build_connection_pool(connection_pool, persistent_connections:)
      connection_pool = Object.const_get(connection_pool) if connection_pool.is_a?(String)
      connection_pool = connection_pool.new if connection_pool.is_a?(Class)
      connection_pool || persistent_connection_pool(persistent_connections)
    end

    # net-http-persistent is available when the application has loaded it.
    # persistent_connections: true loads it, and raises when the gem is missing.
    def persistent_connection_pool(persistent_connections)
      return if persistent_connections == false

      require "net/http/persistent" if persistent_connections
      Net::HTTP::Persistent.new(name: "azure-blob", proxy: :ENV) if defined?(Net::HTTP::Persistent)
    rescue LoadError
      raise AzureBlob::Error, "`persistent_connections` requires the net-http-persistent gem. Add `gem \"net-http-persistent\"` to your Gemfile."
    end

    attr_reader :account_name, :cloud_regions, :access_key, :principal_id, :use_managed_identities, :delegation_key_expiration
  end
end
