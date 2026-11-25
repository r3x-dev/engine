# frozen_string_literal: true

require "test_helper"

module R3x
  module Client
    class GoogleSheetsTest < ActiveSupport::TestCase
      test "read_rows returns hashes keyed by header row" do
        stub_rows([
          ["Name", "Email"],
          ["Ada", "ada@example.com"],
          ["Linus", "linus@example.com"],
        ])

        rows = GoogleSheets.new(
          spreadsheet_id: "spreadsheet-123",
          project: "TEST_APP",
        ).read_rows(range: "Sheet1!A:B", as_hashes: true)

        assert_equal(
          [
            { "Name" => "Ada", "Email" => "ada@example.com" },
            { "Name" => "Linus", "Email" => "linus@example.com" },
          ],
          rows,
        )
        assert_requested :get, "https://sheets.googleapis.com/v4/spreadsheets/spreadsheet-123/values/Sheet1!A:B"
      end

      test "read_rows returns raw rows by default" do
        stub_rows([
          ["Name", "Email"],
          ["Ada", "ada@example.com"],
        ])

        rows = GoogleSheets.new(
          spreadsheet_id: "spreadsheet-123",
          project: "TEST_APP",
        ).read_rows(range: "Sheet1!A:B")

        assert_equal(
          [
            ["Name", "Email"],
            ["Ada", "ada@example.com"],
          ],
          rows,
        )
      end

      test "read_rows pads short rows" do
        stub_rows([
          %w[Name Surname Email],
          %w[Ada Lovelace],
        ])

        rows = GoogleSheets.new(
          spreadsheet_id: "spreadsheet-123",
          project: "TEST_APP",
        ).read_rows(range: "Sheet1!A:C", as_hashes: true)

        assert_equal(
          [
            { "Name" => "Ada", "Surname" => "Lovelace", "Email" => nil },
          ],
          rows,
        )
      end

      test "read_rows returns empty array when the sheet is empty" do
        stub_rows(nil)

        rows = GoogleSheets.new(
          spreadsheet_id: "spreadsheet-123",
          project: "TEST_APP",
        ).read_rows(range: "Sheet1!A:C")

        assert_equal [], rows
      end

      [[], [""], [nil], [" "], %w[Name Name], %w[Name Name Name_2]].each do |headers|
        test "read_rows rejects invalid headers #{headers.inspect}" do
          stub_rows([headers, ["value"]])
          client = GoogleSheets.new(spreadsheet_id: "spreadsheet-123", project: "TEST_APP")

          error = assert_raises(ArgumentError) { client.read_rows(range: "Sheet1!A:C", as_hashes: true) }

          assert_includes error.message, "headers must be nonblank and unique"
          assert_includes error.message, "as_hashes: false"
        end
      end

      test "read_rows rejects data beyond the header row" do
        stub_rows([
          ["Name"],
          ["Ada"],
          %w[Linus second third],
          [],
        ])

        client = GoogleSheets.new(spreadsheet_id: "spreadsheet-123", project: "TEST_APP")

        error = assert_raises(ArgumentError) { client.read_rows(range: "Sheet1!A:C", as_hashes: true) }

        assert_includes error.message, "more cells than headers"
        assert_includes error.message, "as_hashes: false"
      end

      test "read_rows preserves original names including suffixes" do
        stub_rows([%w[Name Name_2], %w[first second]])

        rows = GoogleSheets.new(spreadsheet_id: "spreadsheet-123", project: "TEST_APP").read_rows(range: "Sheet1!A:B", as_hashes: true)

        assert_equal [{ "Name" => "first", "Name_2" => "second" }], rows
      end

      test "raw rows allow blank duplicate and missing headers" do
        raw_rows = [["Name", "Name", ""], %w[first second third fourth]]
        stub_rows(raw_rows)
        client = GoogleSheets.new(spreadsheet_id: "spreadsheet-123", project: "TEST_APP")

        assert_equal raw_rows, client.read_rows(range: "Sheet1!A:D", as_hashes: false)
      end

      private

      def stub_rows(rows)
        GoogleAuth.stubs(:from_env).with(project: "TEST_APP", scope: "sheets.readonly").returns("test-token")
        stub_request(:get, %r{https://sheets.googleapis.com/v4/spreadsheets/spreadsheet-123/values/})
          .with(headers: { "Authorization" => "Bearer test-token" })
          .to_return(
            status: 200,
            body: MultiJSON.generate(rows.nil? ? {} : { "values" => rows }),
            headers: { "Content-Type" => "application/json" },
          )
      end
    end
  end
end
