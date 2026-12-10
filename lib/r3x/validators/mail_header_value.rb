# frozen_string_literal: true

module R3x
  module Validators
    module MailHeaderValue
      def self.validate!(value, header_name:)
        if value.is_a?(String) && value.encoding.ascii_compatible? && value.valid_encoding? && !value.match?(/[\r\n]/)
          return
        end

        raise ArgumentError, "Invalid #{header_name}: expected a single-line string"
      end
    end
  end
end
