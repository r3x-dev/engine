# frozen_string_literal: true

module R3x
  module Client
    class Prometheus
      class Result
        include Enumerable

        attr_reader :result_type

        def initialize(data)
          @result_type = data["resultType"]
          @series = data.fetch("result", []).map { |s| Series.new(s) }
        end

        def each(&)
          series.each(&)
        end

        private

        attr_reader :series
      end
    end
  end
end
