# frozen_string_literal: true

require "json"

module FakeAzureBlob
  # Lets another process steer the fake over HTTP, for example a test suite running against bin/fake-azure-blob:
  #
  #   curl -X POST http://127.0.0.1:10000/_fake/faults -d '{"operation": "PutBlock", "fault": "server_busy", "times": 2}'
  #
  # POST   /_fake/faults    adds a fault, with the options of Faults#add ("key_pattern" for a Regexp key)
  # DELETE /_fake/faults    removes every fault
  # GET    /_fake/requests  lists the requests received
  # DELETE /_fake/requests  forgets them
  # POST   /_fake/clock     moves the clock forward: {"travel": 3600}
  # POST   /_fake/reset     empties the fake: no blobs, faults or requests left
  #
  # These requests are never logged and never get a fault.
  class Control
    PREFIX = "/_fake/"
    FAULT_OPTIONS = %w[times after key container rate seed seconds bytes status code message takes_effect]

    def initialize(server)
      @server = server
    end

    def handles?(request)
      request.path.start_with?(PREFIX)
    end

    def call(request)
      case [ request.method, request.path ]
      when [ "POST", "/_fake/faults" ]
        add_fault(JSON.parse(request.body))
        json(201, {})
      when [ "DELETE", "/_fake/faults" ]
        server.faults.clear
        json(200, {})
      when [ "GET", "/_fake/requests" ]
        json(200, server.requests.map(&:to_h))
      when [ "DELETE", "/_fake/requests" ]
        server.clear_requests
        json(200, {})
      when [ "POST", "/_fake/clock" ]
        server.travel(JSON.parse(request.body).fetch("travel"))
        json(200, {})
      when [ "POST", "/_fake/reset" ]
        server.reset
        json(200, {})
      else
        json(404, error: "Unknown control request #{request.method} #{request.path}")
      end
    rescue JSON::ParserError, ArgumentError, KeyError => error
      json(400, error: error.message)
    end

    private

    attr_reader :server

    def add_fault(params)
      options = params.slice(*FAULT_OPTIONS).transform_keys(&:to_sym)
      options[:key] = Regexp.new(params["key_pattern"]) if params["key_pattern"]
      options[:times] = :always if options[:times] == "always"
      server.inject(params.fetch("operation"), params.fetch("fault"), **options)
    end

    def json(status, body)
      Response.new(status, { "Content-Type" => "application/json" }, JSON.generate(body))
    end
  end
end
