# frozen_string_literal: true

module R3x
  module Triggers
    class Manual < Base
      def initialize(**)
        super(:manual, **)
      end

      def manual?
        true
      end
    end
  end
end
