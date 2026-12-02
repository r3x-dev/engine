# frozen_string_literal: true

module R3x
  module Dashboard
    class ErrorDetails
      def initialize(error)
        @error = error
        @details = R3x::ErrorDetails.new(error)
      end

      def summary
        details.summary
      end

      def body
        return details.body unless error.is_a?(Hash) && details.structured

        [[details.error_class, details.message].compact_blank.join(": "), *details.backtrace].compact_blank.join("\n")
      end

      def details_visible?
        details.details_visible?
      end

      def structured
        details.structured
      end

      private

      attr_reader :details, :error
    end
  end
end
