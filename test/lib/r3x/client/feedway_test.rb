# frozen_string_literal: true

require "test_helper"

module R3x
  module Client
    class FeedwayTest < ActiveSupport::TestCase
      teardown do
        WebMock.reset!
      end

      test "raises when url env is missing" do
        with_env("R3X_FEEDWAY_DRY_RUN" => "false", "FEEDWAY_URL" => nil, "FEEDWAY_API_TOKEN" => "token-123") do
          client = Feedway.new

          error = assert_raises(ArgumentError) { client.publish(content_html: "<p>hello</p>") }

          assert_equal "Missing FEEDWAY_URL", error.message
        end
      end

      test "publish uses updated settings on retry after a missing token" do
        request = stub_request(:post, "https://feedway.test/api/v1/entries")
          .with(headers: { "Authorization" => "Bearer token-123" })
          .to_return(body: '{"result":"created"}', headers: { "Content-Type" => "application/json" })

        with_env("R3X_FEEDWAY_DRY_RUN" => "false", "FEEDWAY_URL_TEST" => "https://old.feedway.test", "FEEDWAY_API_TOKEN_TEST" => nil) do
          client = Feedway.new(url_env: :FEEDWAY_URL_TEST, api_token_env: "FEEDWAY_API_TOKEN_TEST")

          error = assert_raises(ArgumentError) { client.publish(content_html: "<p>hello</p>") }
          assert_equal "Missing FEEDWAY_API_TOKEN_TEST", error.message

          with_env("FEEDWAY_URL_TEST" => "https://feedway.test/", "FEEDWAY_API_TOKEN_TEST" => "token-123") do
            assert_equal "created", client.publish(content_html: "<p>hello</p>").fetch("result")
            assert_requested request
          end
        end
      end

      test "rejects url env names outside feedway prefix" do
        with_env("OTHER_URL" => "https://feedway.test", "FEEDWAY_API_TOKEN" => "token-123") do
          error = assert_raises(ArgumentError) do
            Feedway.new(url_env: "OTHER_URL", api_token_env: "FEEDWAY_API_TOKEN")
          end

          assert_equal "Env key must be 'FEEDWAY_URL' or start with 'FEEDWAY_URL_'", error.message
        end
      end

      test "rejects api token env names outside feedway prefix" do
        with_env("FEEDWAY_URL" => "https://feedway.test", "OTHER_TOKEN" => "token-123") do
          error = assert_raises(ArgumentError) do
            Feedway.new(url_env: "FEEDWAY_URL", api_token_env: "OTHER_TOKEN")
          end

          assert_equal "Env key must be 'FEEDWAY_API_TOKEN' or start with 'FEEDWAY_API_TOKEN_'", error.message
        end
      end

      test "publish sends POST request with correct payload and headers in real mode" do
        stub_request(:post, "https://feedway.test/api/v1/entries")
          .with(
            body: '{"content_html":"<p>hello</p>","title":"My Title"}',
            headers: {
              "Authorization" => "Bearer token-123",
            },
          )
          .to_return(
            status: 201,
            body: MultiJSON.generate({ "result" => "created", "id" => "sha256-v1:abc" }),
            headers: { "Content-Type" => "application/json" },
          )

        with_client_env do
          with_env("R3X_FEEDWAY_DRY_RUN" => "false") do
            client = Feedway.new
            result = client.publish(content_html: "<p>hello</p>", title: "My Title")

            assert_equal "created", result["result"]
            assert_equal "sha256-v1:abc", result["id"]
          end
        end
      end

      test "publish sends an optional named feed in real mode" do
        stub_request(:post, "https://feedway.test/api/v1/entries")
          .with(
            body: '{"content_html":"<p>hello</p>","title":"My Title","feed":"madeira-news"}',
            headers: {
              "Authorization" => "Bearer token-123",
            },
          )
          .to_return(
            status: 201,
            body: MultiJSON.generate({ "result" => "created", "id" => "sha256-v1:abc" }),
            headers: { "Content-Type" => "application/json" },
          )

        with_client_env do
          with_env("R3X_FEEDWAY_DRY_RUN" => "false") do
            result = Feedway.new.publish(
              content_html: "<p>hello</p>",
              title: "My Title",
              feed: "madeira-news",
            )

            assert_equal "created", result["result"]
            assert_equal "sha256-v1:abc", result["id"]
          end
        end
      end

      test "publish includes native report JSON alongside HTML" do
        report = { "intro" => "Today", "sections" => [] }
        stub_request(:post, "https://feedway.test/api/v1/entries")
          .with(body: { content_html: "<p>Today</p>", feed: "daily-briefing", data_json: report })
          .to_return(status: 201, body: '{"result":"created","id":"entry-123"}', headers: { "Content-Type" => "application/json" })

        with_client_env do
          with_env("R3X_FEEDWAY_DRY_RUN" => "false") do
            result = Feedway.new.publish(content_html: "<p>Today</p>", feed: "daily-briefing", data_json: report)

            assert_equal "entry-123", result.fetch("id")
          end
        end
      end

      test "publish sends an explicitly blank feed and raises on a 422 response" do
        stub_request(:post, "https://feedway.test/api/v1/entries")
          .with(
            body: '{"content_html":"<p>hello</p>","feed":""}',
            headers: {
              "Authorization" => "Bearer token-123",
            },
          )
          .to_return(
            status: 422,
            body: MultiJSON.generate({ "error" => "feed must be a slug" }),
            headers: { "Content-Type" => "application/json" },
          )

        with_client_env do
          with_env("R3X_FEEDWAY_DRY_RUN" => "false") do
            error = assert_raises(HTTPX::HTTPError) do
              Feedway.new.publish(content_html: "<p>hello</p>", feed: "")
            end

            assert_requested(
              :post,
              "https://feedway.test/api/v1/entries",
              body: '{"content_html":"<p>hello</p>","feed":""}',
            )
            assert_equal 422, error.response.status
          end
        end
      end

      test "publish returns dry_run result and logs intent when dry run is active" do
        result = nil
        output = capture_logged_output do
          with_env("R3X_FEEDWAY_DRY_RUN" => "true", "FEEDWAY_URL_TEST" => nil, "FEEDWAY_API_TOKEN_TEST" => nil) do
            client = Feedway.new(url_env: "FEEDWAY_URL_TEST", api_token_env: "FEEDWAY_API_TOKEN_TEST")
            result = client.publish(content_html: "<p>hello</p>", title: "My Title")
          end
        end

        assert_equal({ "mode" => "dry_run", "result" => "dry_run", "id" => "dry-run-feedway-id" }, result)
        assert_includes output, "DRY-RUN"
        assert_includes output, "action=publish"
        assert_includes output, "content_length=12"
        assert_includes output, "title="
        assert_includes output, "My Title"
      end

      test "publish requires content_html" do
        client = Feedway.new

        assert_raises(ArgumentError) do
          client.publish(content_html: "")
        end

        assert_raises(ArgumentError) do
          client.publish(content_html: nil)
        end
      end

      test "context client helper builds feedway client" do
        with_client_env do
          client = R3x::Workflow::Context::Client.feedway

          assert_instance_of Feedway, client
          assert_equal "dry_run", client.publish(content_html: "<p>hello</p>").fetch("result")
        end
      end

      private

      def with_client_env(&)
        with_env(
          "FEEDWAY_URL"       => "https://feedway.test/",
          "FEEDWAY_API_TOKEN" => "token-123",
          &
        )
      end

      def with_env(hash)
        originals = hash.each_with_object({}) { |(key, _), memo| memo[key] = ENV[key] }
        hash.each { |key, value| ENV[key] = value }
        yield
      ensure
        originals.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
      end
    end
  end
end
