# frozen_string_literal: true

module R3x
  module Client
    class Prometheus
      class Result
        Series = Struct.new(:data) do
          def metric
            data["metric"]
          end

          def value
            data.dig("value", 1)
          end

          def timestamp
            data.dig("value", 0)
          end
        end
      end
    end
  end
end
