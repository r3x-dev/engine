# frozen_string_literal: true

module R3x
  module Client
    class Ocr
      class Result
        Page = Struct.new(:data) do
          def text; data["ParsedText"]; end

          def success?; data["FileParseExitCode"].to_i == 1; end

          def error_message; data["ErrorMessage"]; end

          def error_details; data["ErrorDetails"]; end
        end
      end
    end
  end
end
