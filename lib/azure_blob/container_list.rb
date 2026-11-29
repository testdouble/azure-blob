# frozen_string_literal: true

require_relative "blob_list"

module AzureBlob
  # Enumerator class to lazily iterate over a list of container names.
  class ContainerList < BlobList
    private

    def current_page
      document
        .get_elements("//EnumerationResults/Containers/Container/Name")
        .map { |element| element.text }
    end
  end
end
