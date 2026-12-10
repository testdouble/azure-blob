# frozen_string_literal: true

require "socket"

module FakeAzureBlob
  # The fake Azure Blob service, listening on a local port. Start it, point a client at #url, then inject faults:
  #
  #   fake = FakeAzureBlob::Server.new(containers: { "private" => nil, "public" => "blob" }).start
  #   client = AzureBlob::Client.new(account_name: fake.account_name, access_key: fake.access_key, host: fake.url, container: "private")
  #   fake.inject("PutBlob", :server_busy)
  #   fake.operations # => [ "PutBlob" ]
  #   fake.stop
  class Server
    LoggedRequest = Struct.new(:operation, :method, :path, :container_name, :blob_name, :status, :fault, keyword_init: true)

    attr_reader :account_name, :access_key, :host, :port, :storage, :faults, :clock, :identity, :service
    # Seconds a connection can stay idle before the fake closes it. Nil keeps connections open.
    attr_accessor :idle_timeout

    # containers: the containers to create at start, with their public access ("blob", "container" or nil).
    # limits: Azure limits to change, see BlobService::LIMITS.
    # idle_timeout: closes a connection left idle this many seconds, like Azure's load balancer does.
    def initialize(account_name: ACCOUNT_NAME, access_key: ACCESS_KEY, host: "127.0.0.1", port: 0, containers: {}, limits: {}, idle_timeout: nil)
      @account_name = account_name
      @access_key = access_key
      @host = host
      @requested_port = port
      @containers = containers
      @limits = limits
      @idle_timeout = @initial_idle_timeout = idle_timeout
      @clock = Clock.new
      @storage = Storage.new(@clock)
      @identity = Identity.new(@clock)
      @faults = Faults.new
      authorization = Authorization.new(account_name:, access_key:, clock: @clock, identity: @identity)
      @service = BlobService.new(account_name:, storage: @storage, authorization:, identity: @identity, clock: @clock, limits:, local_address: -> { [ @host, @port ] })
      @control = Control.new(self)
      @log = []
      @clients = {}
      @mutex = Mutex.new
      create_containers
    end

    def start
      @listener = TCPServer.new(host, @requested_port)
      @port = @listener.local_address.ip_port
      @accept_thread = Thread.new { accept_connections }
      self
    end

    def stop
      @listener&.close
      @accept_thread&.join(1)
      disconnect_clients
    end

    # The blob endpoint, path style like Azurite: http://127.0.0.1:10000/devstoreaccount1
    def url
      "http://#{host}:#{port}/#{account_name}"
    end

    # The managed identity endpoint of an App Service (IDENTITY_ENDPOINT). Send identity.header in X-IDENTITY-HEADER.
    # It uses localhost so its connections are not counted as connections to the blob endpoint.
    def identity_endpoint
      "http://localhost:#{port}/msi/token"
    end

    # See Faults#add.
    def inject(operation, fault, **options)
      faults.add(operation, fault, **options)
    end

    # The requests the fake received, oldest first, with the operation, the status answered and the fault applied.
    def requests
      @mutex.synchronize { @log.dup }
    end

    # The operation of each request received: [ "PutBlock", "PutBlock", "PutBlockList" ]
    def operations
      requests.map(&:operation)
    end

    def clear_requests
      @mutex.synchronize { @log.clear }
    end

    # Moves the clock of the fake forward, e.g. to expire signed URLs and tokens.
    def travel(seconds)
      clock.travel(seconds)
    end

    # Azure's limits, which a test can lower: fake.limits[:copy_blob_from_url_max_size] = 10
    def limits
      service.limits
    end

    # Back to how it started: the start containers only, empty, no faults, no requests, the real time.
    # Requests still running, like a slow response, are dropped so they cannot reach the next test.
    def reset
      disconnect_clients
      storage.synchronize do
        storage.clear
        create_containers
      end
      faults.clear
      identity.clear
      clock.reset
      limits.replace(BlobService::LIMITS.merge(@limits))
      self.idle_timeout = @initial_idle_timeout
      clear_requests
    end

    def create_container(name, public_access: nil)
      storage.synchronize { storage.create_container(name, public_access:) }
    end

    private

    def create_containers
      @containers.each { |name, public_access| storage.create_container(name.to_s, public_access:) }
    end

    def accept_connections
      loop do
        socket = @listener.accept
        @mutex.synchronize { @clients[socket] = Thread.new { serve(socket) } }
      end
    rescue IOError, SystemCallError
      # The listener was closed by stop.
    end

    # Closes every connection but the current one, which is answering a reset from the control requests.
    def disconnect_clients
      clients = @mutex.synchronize { @clients.reject { |_socket, thread| thread == Thread.current } }
      clients.each_key { |socket| socket.close unless socket.closed? }
      clients.each_value { |thread| thread.join(0.5) || thread.kill }
    end

    def serve(socket)
      connection = Connection.new(socket)
      while (request = connection.read_request(idle_timeout:))
        respond(connection, request)
        break if connection.closed? || !request.keep_alive?
      end
    rescue IOError, SystemCallError
      # The client went away, or stop closed the connection.
    ensure
      connection&.close
      @mutex.synchronize { @clients.delete(socket) }
    end

    # Answers one request, unless a fault breaks it. This is where each fault happens on the connection.
    def respond(connection, request)
      return connection.write(request, @control.call(request)) if @control.handles?(request)

      request.operation = operation_for(request)
      fault = faults.take(request)

      case fault&.name
      when nil
        deliver(connection, request, service.call(request))
      when :reset_connection
        log(request, nil, fault)
        connection.reset
      when :close_connection
        log(request, nil, fault)
        connection.close
      when :slow_response
        # The operation takes effect at once, the answer comes late.
        response = service.call(request)
        log(request, response, fault)
        sleep fault.seconds
        connection.write(request, response)
      when :lost_response
        # The operation takes effect, but the client never gets the answer.
        log(request, service.call(request), fault)
        connection.reset
      when :truncated_body
        response = service.call(request)
        deliver(connection, request, response, fault:, body: response.body.byteslice(0, fault.bytes))
        connection.close
      when :stalled_body
        response = service.call(request)
        deliver(connection, request, response, fault:, body: response.body.byteslice(0, fault.bytes))
        sleep fault.seconds
        connection.close
      when :corrupted_body
        response = service.call(request)
        deliver(connection, request, response, fault:, body: corrupt(response.body))
      else
        service.call(request) if fault.takes_effect?
        deliver(connection, request, service.error_response(request, fault.error), fault:)
      end
    rescue IOError, SystemCallError
      raise
    rescue StandardError => error
      # A bug in the fake: answer 500 with the error so the failing test shows it.
      warn "FakeAzureBlob: #{error.class}: #{error.message}\n#{error.backtrace.first(5).join("\n")}"
      connection.write(request, Response.new(500, { "Content-Type" => "text/plain" }, "FakeAzureBlob error: #{error.class}: #{error.message}"))
    end

    def operation_for(request)
      BlobService.operation_for(request)
    rescue AzureError
      nil
    end

    # Logs the request before answering, so a test sees it as soon as the client has its answer.
    def deliver(connection, request, response, fault: nil, body: response.body)
      log(request, response, fault)
      connection.write(request, response, body:)
    end

    def log(request, response, fault)
      entry = LoggedRequest.new(
        operation: request.operation,
        method: request.method,
        path: request.path,
        container_name: (request.container_name rescue nil),
        blob_name: (request.blob_name rescue nil),
        status: response&.status,
        fault: fault&.name,
      )
      @mutex.synchronize { @log << entry }
    end

    # Flips the bits of one byte in the middle of the body. The length stays the same.
    def corrupt(body)
      return body if body.empty?

      body.dup.tap { |corrupted| corrupted.setbyte(body.bytesize / 2, body.getbyte(body.bytesize / 2) ^ 0xFF) }
    end
  end
end
