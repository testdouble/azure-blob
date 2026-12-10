# frozen_string_literal: true

module FakeAzureBlob
  # The faults a test programs into the fake, e.g.
  #
  #   fake.inject("PutBlock", :server_busy)                       # the next Put Block gets 503 ServerBusy
  #   fake.inject("GetBlob", :reset_connection, times: 2)         # the next two Get Blob lose their connection
  #   fake.inject("AppendBlock", :lost_response)                  # the block is appended, the answer never comes
  #   fake.inject(:any, :internal_error, rate: 0.05, seed: 1)     # 5% of all requests fail, the same ones every run
  #
  # Each request is checked against the faults in the order they were added. The first one that matches decides
  # what goes wrong. Server#respond shows what each fault does on the connection.
  class Faults
    # Faults answered with an Azure error. The :error fault takes any status:, code: and message:.
    ERRORS = {
      server_busy: "ServerBusy",
      internal_error: "InternalError",
      operation_timed_out: "OperationTimedOut",
      error: nil,
    }

    # Faults that break the connection or the answer itself.
    CONNECTION_FAULTS = %i[reset_connection close_connection slow_response lost_response truncated_body stalled_body corrupted_body]

    # The options each fault takes, besides the ones that pick the requests.
    OPTIONS = {
      error: %i[status code message headers takes_effect],
      server_busy: %i[message headers takes_effect],
      internal_error: %i[message headers takes_effect],
      operation_timed_out: %i[message headers takes_effect],
      slow_response: %i[seconds],
      truncated_body: %i[bytes],
      stalled_body: %i[bytes seconds],
    }

    OPERATIONS = (
      BlobService::ACCOUNT_OPERATIONS.values + BlobService::CONTAINER_OPERATIONS.values + BlobService::BLOB_OPERATIONS.values +
      %w[PutBlockFromUrl CopyBlobFromUrl PutBlobFromUrl CopyBlob GetToken]
    ).uniq

    def initialize
      @faults = []
      @mutex = Mutex.new
    end

    # Adds a fault for the requests of an operation: "PutBlock", an array of operations, or :any.
    #
    # The next request of the operation gets the fault. Pass times: 3 for the next three, or times: :always.
    # after: 2 lets two requests through first. key: and container: only pick the requests for that blob
    # (a name or a Regexp) or that container. rate: 0.1 picks one request in ten at random,
    # and seed: makes it pick the same ones on every run.
    def add(operation, fault, times: nil, after: 0, key: nil, container: nil, rate: nil, seed: nil, **options)
      fault = fault.to_sym
      operations = Array(operation).map(&:to_s)
      check(fault, operations, options)

      times ||= rate ? :always : 1
      Fault.new(fault, operations:, times:, after:, key:, container:, rate:, random: Random.new(seed || Random.new_seed), options:).tap do |added|
        @mutex.synchronize { @faults << added }
      end
    end

    # The fault for this request, or nil. Counts the request against the times and after of the fault.
    def take(request)
      @mutex.synchronize do
        fault = @faults.find { |candidate| candidate.matches?(request) && candidate.fire? }
        @faults.delete(fault) if fault&.used_up?
        fault
      end
    end

    def clear
      @mutex.synchronize { @faults.clear }
    end

    def empty?
      @mutex.synchronize { @faults.empty? }
    end

    private

    def check(fault, operations, options)
      unless ERRORS.key?(fault) || CONNECTION_FAULTS.include?(fault)
        raise ArgumentError, "Unknown fault #{fault.inspect}. Faults: #{(ERRORS.keys + CONNECTION_FAULTS).join(", ")}"
      end

      unknown_operations = operations - OPERATIONS - [ "any" ]
      raise ArgumentError, "Unknown operation #{unknown_operations.join(", ")}. Operations: #{OPERATIONS.join(", ")}, any" if unknown_operations.any?

      unknown_options = options.keys - OPTIONS.fetch(fault, [])
      raise ArgumentError, "#{fault} does not take #{unknown_options.join(", ")}" if unknown_options.any?
      raise ArgumentError, "error needs a code:, e.g. code: \"ServerBusy\"" if fault == :error && !options[:code]
    end
  end

  class Fault
    attr_reader :name, :options

    def initialize(name, operations:, times:, after:, key:, container:, rate:, random:, options:)
      @name = name
      @operations = operations
      @times = times
      @after = after
      @key = key
      @container = container
      @rate = rate
      @random = random
      @options = options
    end

    def matches?(request)
      (@operations.include?("any") || @operations.include?(request.operation)) &&
        (@key.nil? || @key === request.blob_name) &&
        (@container.nil? || @container == request.container_name)
    rescue AzureError
      false
    end

    # Whether this matching request gets the fault.
    def fire?
      if @after > 0
        @after -= 1
        return false
      end
      return false if @rate && @random.rand >= @rate

      @times -= 1 if @times.is_a?(Integer)
      true
    end

    def used_up?
      @times.is_a?(Integer) && @times <= 0
    end

    def error?
      Faults::ERRORS.key?(name)
    end

    # The Azure error an error fault answers with.
    def error
      code = Faults::ERRORS[name] || options.fetch(:code)
      AzureError.new(code, status: options[:status], message: options[:message], headers: options.fetch(:headers, {}))
    end

    # Error faults answer without doing the operation, unless takes_effect: true.
    # Azure can do that too: an OperationTimedOut write may or may not have happened.
    def takes_effect?
      options.fetch(:takes_effect, false)
    end

    def seconds
      options.fetch(:seconds, 1)
    end

    def bytes
      options.fetch(:bytes, 0)
    end
  end
end
