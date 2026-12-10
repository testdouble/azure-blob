# frozen_string_literal: true

require "monitor"

module FakeAzureBlob
  # Everything the fake stores, in memory: the containers, their blobs, and the blocks not committed yet.
  # Requests run one at a time against it (synchronize), so every operation is atomic like in Azure.
  class Storage
    include MonitorMixin

    attr_reader :containers

    def initialize(clock)
      super()
      @clock = clock
      @containers = {}
      @etags = 0
    end

    def container(name)
      containers[name]
    end

    def create_container(name, public_access: nil, metadata: {})
      containers[name] = Container.new(name:, public_access:, metadata:, created_at: clock.now, etag: next_etag)
    end

    def delete_container(name)
      containers.delete(name)
    end

    # ETags only have to change on every write. Azure's look like "0x8DE1A2B3C4D5E6F".
    def next_etag
      @etags += 1
      format('"0x8DE%013X"', @etags)
    end

    def clear
      containers.clear
    end

    private

    attr_reader :clock
  end

  class Container
    attr_reader :name, :blobs, :uncommitted_blocks, :created_at
    attr_accessor :public_access, :metadata, :etag

    def initialize(name:, public_access:, metadata:, created_at:, etag:)
      @name = name
      @public_access = public_access
      @metadata = metadata
      @created_at = created_at
      @etag = etag
      @blobs = {}
      # Blocks sent with Put Block, by blob name then block id, until Put Block List commits them.
      @uncommitted_blocks = Hash.new { |blocks, blob_name| blocks[blob_name] = {} }
    end

    def last_modified
      created_at
    end
  end

  class Blob
    attr_accessor :name, :type, :data, :content_type, :content_encoding, :content_language, :content_disposition,
      :cache_control, :content_md5, :metadata, :tags, :etag, :created_at, :last_modified, :committed_blocks,
      :append_block_count, :copy

    def initialize(name:, type:, data: "".b, created_at:, etag:)
      @name = name
      @type = type
      @data = data.b
      @metadata = {}
      @tags = {}
      @created_at = created_at
      @last_modified = created_at
      @etag = etag
      @committed_blocks = []
      @append_block_count = 0
    end

    def size
      data.bytesize
    end

    def block_blob?
      type == "BlockBlob"
    end

    def append_blob?
      type == "AppendBlob"
    end
  end
end
