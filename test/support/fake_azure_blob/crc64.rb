# frozen_string_literal: true

require "base64"

module FakeAzureBlob
  # The CRC64 Azure sends back in x-ms-content-crc64: CRC-64/NVME, little endian, in base64.
  #
  # The 64-bit value is kept in two 32-bit halves, which Ruby computes much faster than one big integer.
  module Crc64
    POLYNOMIAL = 0x9A6C9329AC4BC9B5
    TABLE = Array.new(256) { |index| 8.times.reduce(index) { |crc, _| crc.odd? ? (crc >> 1) ^ POLYNOMIAL : crc >> 1 } }
    LOW = TABLE.map { |value| value & 0xFFFFFFFF }
    HIGH = TABLE.map { |value| value >> 32 }

    def self.base64digest(data)
      high = low = 0xFFFFFFFF
      data.each_byte do |byte|
        index = (low ^ byte) & 0xFF
        low = LOW[index] ^ ((low >> 8) | ((high & 0xFF) << 24))
        high = HIGH[index] ^ (high >> 8)
      end
      Base64.strict_encode64([ low ^ 0xFFFFFFFF, high ^ 0xFFFFFFFF ].pack("L<L<"))
    end
  end
end
