# frozen_string_literal: true

module R3x
  module Triggers
    TYPES = { manual: Manual, schedule: Schedule }.freeze
    private_constant :TYPES

    class << self
      def supported_types
        TYPES.keys
      end

      def resolve(type)
        TYPES.fetch(type.to_sym) do
          raise ArgumentError, "Unknown trigger type: #{type}. Supported types: #{supported_types.map(&:inspect).join(', ')}"
        end
      end
    end
  end
end
