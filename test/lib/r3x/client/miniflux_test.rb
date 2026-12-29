# frozen_string_literal: true

require "test_helper"

module R3x
  module Client
    class MinifluxTest < ActiveSupport::TestCase
      teardown do
        WebMock.reset!
      end

      test "raises when url env is missing" do
        with_env("MINIFLUX_URL" => nil, "MINIFLUX_API_KEY" => "api-key") do
          error = assert_raises(ArgumentError) do
            Miniflux.new(url_env: "MINIFLUX_URL", api_key_env: "MINIFLUX_API_KEY")
          end

          assert_equal "Missing MINIFLUX_URL", error.message
        end
      end

      test "raises when api key env is missing" do
        with_env("MINIFLUX_URL" => "https://miniflux.test", "MINIFLUX_API_KEY" => nil) do
          error = assert_raises(ArgumentError) do
            Miniflux.new(url_env: "MINIFLUX_URL", api_key_env: "MINIFLUX_API_KEY")
          end

          assert_equal "Missing MINIFLUX_API_KEY", error.message
        end
      end

      test "rejects url env names outside miniflux prefix" do
        with_env("FEED_READER_URL" => "https://miniflux.test", "MINIFLUX_API_KEY" => "api-key") do
          error = assert_raises(ArgumentError) do
            Miniflux.new(url_env: "FEED_READER_URL", api_key_env: "MINIFLUX_API_KEY")
          end

          assert_equal "Env key must be 'MINIFLUX_URL' or start with 'MINIFLUX_URL_'", error.message
        end
      end

      test "rejects api key env names outside miniflux prefix" do
        with_env("MINIFLUX_URL" => "https://miniflux.test", "FEED_READER_API_KEY" => "api-key") do
          error = assert_raises(ArgumentError) do
            Miniflux.new(url_env: "MINIFLUX_URL", api_key_env: "FEED_READER_API_KEY")
          end

          assert_equal "Env key must be 'MINIFLUX_API_KEY' or start with 'MINIFLUX_API_KEY_'", error.message
        end
      end

      test "entries fetches latest unread entries with defaults and auth header" do
        stub_entries_request("/v1/entries", query: {
          "status"    => "unread",
          "limit"     => "20",
          "order"     => "published_at",
          "direction" => "desc",
        })

        result = with_client_env do
          Miniflux.new.entries
        end

        assert_equal 1, result["total"]
        assert_equal "Hello", result.dig("entries", 0, "title")
        assert_equal "preserved", result["upstream_field"]
      end

      test "entries supports custom env names with miniflux prefixes" do
        stub_request(:get, "https://custom-miniflux.test/v1/entries")
          .with(
            query: {
              "status"    => "unread",
              "limit"     => "20",
              "order"     => "published_at",
              "direction" => "desc",
            },
            headers: { "X-Auth-Token" => "custom-api-key" },
          )
          .to_return(
            status: 200,
            body: MultiJSON.generate("total" => 0, "entries" => []),
            headers: { "Content-Type" => "application/json" },
          )

        result = with_env(
          "MINIFLUX_URL_CUSTOM"     => "https://custom-miniflux.test",
          "MINIFLUX_API_KEY_CUSTOM" => "custom-api-key",
        ) do
          Miniflux.new(url_env: "MINIFLUX_URL_CUSTOM", api_key_env: "MINIFLUX_API_KEY_CUSTOM").entries
        end

        assert_equal 0, result["total"]
      end

      test "entries passes explicit query params" do
        stub_entries_request("/v1/entries", query: {
          "status"    => "read",
          "limit"     => "5",
          "order"     => "id",
          "direction" => "asc",
        })

        result = with_client_env do
          Miniflux.new(url_env: "MINIFLUX_URL", api_key_env: "MINIFLUX_API_KEY").entries(
            status: "read",
            limit: 5,
            order: "id",
            direction: "asc",
          )
        end

        assert_equal 1, result["total"]
      end

      test "category_entries uses category path and query params" do
        stub_entries_request("/v1/categories/22/entries", query: {
          "status"    => "unread",
          "limit"     => "5",
          "order"     => "published_at",
          "direction" => "desc",
        })

        result = with_client_env do
          Miniflux.new(url_env: "MINIFLUX_URL", api_key_env: "MINIFLUX_API_KEY").category_entries(
            category_id: "22",
            limit: 5,
          )
        end

        assert_equal 1, result["total"]
      end

      test "category_entries omits status when explicitly nil" do
        stub_request(:get, "https://miniflux.test/v1/categories/22/entries")
          .with(
            query: {
              "limit"     => "5",
              "order"     => "published_at",
              "direction" => "asc",
            },
            headers: { "X-Auth-Token" => "api-key" },
          )
          .to_return(
            status: 200,
            body: MultiJSON.generate("total" => 0, "entries" => []),
            headers: { "Content-Type" => "application/json" },
          )

        result = with_client_env do
          Miniflux.new(url_env: "MINIFLUX_URL", api_key_env: "MINIFLUX_API_KEY").category_entries(
            category_id: 22,
            status: nil,
            limit: 5,
            direction: "asc",
          )
        end

        assert_equal 0, result["total"]
      end

      test "entries supports passing arbitrary custom query filters" do
        stub_entries_request("/v1/entries", query: {
          "status"    => "unread",
          "limit"     => "20",
          "order"     => "published_at",
          "direction" => "desc",
          "starred"   => "true",
          "offset"    => "10",
        })

        result = with_client_env do
          Miniflux.new(url_env: "MINIFLUX_URL", api_key_env: "MINIFLUX_API_KEY").entries(
            starred: true,
            offset: 10,
          )
        end

        assert_equal 1, result["total"]
      end

      test "entries raises on non-success status" do
        stub_request(:get, "https://miniflux.test/v1/entries")
          .with(
            query: {
              "status"    => "unread",
              "limit"     => "20",
              "order"     => "published_at",
              "direction" => "desc",
            },
            headers: { "X-Auth-Token" => "api-key" },
          )
          .to_return(status: 500, body: "internal error")

        with_client_env do
          client = Miniflux.new(url_env: "MINIFLUX_URL", api_key_env: "MINIFLUX_API_KEY")

          assert_raises(HTTPX::HTTPError) { client.entries }
        end
      end

      test "refresh_feed sends an authenticated PUT request for the selected feed" do
        request = stub_request(:put, "https://miniflux.test/v1/feeds/80/refresh")
          .with(headers: { "X-Auth-Token" => "api-key" })
          .to_return(status: 204)

        with_client_env do
          with_env("R3X_MINIFLUX_DRY_RUN" => "false") do
            assert Miniflux.new.refresh_feed(feed_id: "80")
          end
        end

        assert_requested request, times: 1
      end

      test "refresh_feed propagates HTTP errors" do
        stub_request(:put, "https://miniflux.test/v1/feeds/80/refresh").to_return(status: 503)

        with_client_env do
          with_env("R3X_MINIFLUX_DRY_RUN" => "false") do
            client = Miniflux.new

            assert_raises(HTTPX::HTTPError) { client.refresh_feed(feed_id: 80) }
          end
        end
      end

      test "mark_category_entries_as_read sends PUT request to category mark-all-as-read endpoint" do
        request = stub_request(:put, "https://miniflux.test/v1/categories/12/mark-all-as-read")
          .with(headers: { "X-Auth-Token" => "api-key" })
          .to_return(status: 204)

        result = with_client_env do
          with_env("R3X_MINIFLUX_DRY_RUN" => "false") do
            Miniflux.new(url_env: "MINIFLUX_URL", api_key_env: "MINIFLUX_API_KEY")
              .mark_category_entries_as_read(category_id: 12)
          end
        end

        assert result
        assert_requested request, times: 1
      end

      test "update_entries sends selected ids and status" do
        delivered = nil
        stub_request(:put, "https://miniflux.test/v1/entries")
          .with(headers: { "X-Auth-Token" => "api-key" })
          .to_return do |request|
            delivered = MultiJSON.parse(request.body)

            { status: 204 }
          end

        result = with_client_env do
          with_env("R3X_MINIFLUX_DRY_RUN" => "false") do
            Miniflux.new(url_env: "MINIFLUX_URL", api_key_env: "MINIFLUX_API_KEY")
              .update_entries(entry_ids: ["123", 456], status: "read")
          end
        end

        assert_same true, result
        assert_equal({ "entry_ids" => [123, 456], "status" => "read" }, delivered)
      end

      [302, 307, 200].each do |status|
        test "update_entries rejects HTTP #{status} without repeating the PUT" do
          request = stub_request(:put, "https://miniflux.test/v1/entries")
            .to_return(status:, headers: { "Location" => "https://login.test/session" }, body: "private response")

          client = with_client_env { Miniflux.new }
          error = with_env("R3X_MINIFLUX_DRY_RUN" => "false") do
            assert_raises(RuntimeError) { client.update_entries(entry_ids: [123], status: "read") }
          end

          assert_equal "Unexpected Miniflux PUT status #{status}", error.message
          assert_requested request, times: 1
        end
      end

      [[nil, nil], ["true", nil], %w[true false], %w[false true]].each do |global, miniflux|
        test "dry run blocks writes with global #{global.inspect} and Miniflux #{miniflux.inspect}" do
          with_client_env do
            with_env("R3X_DRY_RUN" => global, "R3X_MINIFLUX_DRY_RUN" => miniflux) do
              client = Miniflux.new
              output = capture_logged_output do
                assert_same false, client.update_entries(entry_ids: [123], status: "read", starred: false)
                assert_not client.mark_category_entries_as_read(category_id: 12)
                assert_not client.refresh_feed(feed_id: 80)
              end

              assert_includes output, "DRY-RUN"
              assert_not_requested :put, %r{https://miniflux.test/}
            end
          end
        end
      end

      [["false", nil], [nil, "false"], %w[false false]].each do |global, miniflux|
        test "write policy allows delivery with global #{global.inspect} and Miniflux #{miniflux.inspect}" do
          request = stub_request(:put, "https://miniflux.test/v1/entries")
                    .with(body: { entry_ids: [123], starred: false }.to_json)
                    .to_return(status: 204)

          with_client_env do
            with_env("R3X_DRY_RUN" => global, "R3X_MINIFLUX_DRY_RUN" => miniflux) do
              assert Miniflux.new.update_entries(entry_ids: [123], starred: false)
            end
          end

          assert_requested request, times: 1
        end
      end

      test "dry run still reads entries" do
        request = stub_entries_request("/v1/entries", query: {
          "status" => "unread", "limit" => "20", "order" => "published_at", "direction" => "desc"
        })

        with_client_env do
          with_env("R3X_MINIFLUX_DRY_RUN" => "true") do
            assert_equal 1, Miniflux.new.entries.fetch("total")
          end
        end

        assert_requested request, times: 1
      end

      test "real writes propagate HTTP errors" do
        request = stub_request(:put, "https://miniflux.test/v1/entries")
          .to_return(status: 503, body: "private response")

        client = with_client_env { Miniflux.new }
        error = with_env("R3X_MINIFLUX_DRY_RUN" => "false") do
          assert_raises(HTTPX::HTTPError) { client.update_entries(entry_ids: [123], status: "read") }
        end

        assert_equal 503, error.status
        assert_equal "Miniflux PUT failed with status 503", error.message
        assert_nil error.cause
        assert_requested request, times: 1
      end

      test "update_entries rejects empty ids" do
        with_client_env do
          client = Miniflux.new(url_env: "MINIFLUX_URL", api_key_env: "MINIFLUX_API_KEY")
          error = assert_raises(ArgumentError) { client.update_entries(entry_ids: [], status: "read") }

          assert_equal "entry_ids must not be empty", error.message
        end
      end

      test "update_entries requires an update" do
        with_client_env do
          client = Miniflux.new(url_env: "MINIFLUX_URL", api_key_env: "MINIFLUX_API_KEY")
          error = assert_raises(ArgumentError) { client.update_entries(entry_ids: [123]) }

          assert_equal "status or starred is required", error.message
        end
      end

      test "context client builds miniflux client" do
        with_client_env do
          client = R3x::Workflow::Context::Client.miniflux(
            url_env: "MINIFLUX_URL",
            api_key_env: "MINIFLUX_API_KEY",
          )

          assert_instance_of Miniflux, client
        end
      end

      test "context client builds miniflux client with default env names" do
        stub_entries_request("/v1/entries", query: {
          "status"    => "unread",
          "limit"     => "20",
          "order"     => "published_at",
          "direction" => "desc",
        })

        result = with_client_env do
          R3x::Workflow::Context::Client.miniflux.entries
        end

        assert_equal 1, result["total"]
      end

      private

      def stub_entries_request(path, query:)
        stub_request(:get, "https://miniflux.test#{path}")
          .with(
            query:,
            headers: { "X-Auth-Token" => "api-key" },
          )
          .to_return(
            status: 200,
            body: MultiJSON.generate(
              "total"          => 1,
              "entries"        => [
                {
                  "id"           => 123,
                  "status"       => query.fetch("status"),
                  "published_at" => "2026-06-04T08:15:00Z",
                  "title"        => "Hello",
                  "url"          => "https://example.test/hello",
                },
              ],
              "upstream_field" => "preserved",
            ),
            headers: { "Content-Type" => "application/json" },
          )
      end

      def with_client_env(&)
        with_env(
          "MINIFLUX_URL"     => "https://miniflux.test/",
          "MINIFLUX_API_KEY" => "api-key",
          &
        )
      end
    end
  end
end
