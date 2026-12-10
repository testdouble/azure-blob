# frozen_string_literal: true

module FakeAzureBlob
  # The time of the fake. Signed URLs, tokens and request dates are checked against it.
  # A test can move it forward to expire a signed URL without waiting.
  class Clock
    def initialize
      @offset = 0
    end

    def now
      Time.now.utc + @offset
    end

    def travel(seconds)
      @offset += seconds
    end

    def reset
      @offset = 0
    end
  end
end
