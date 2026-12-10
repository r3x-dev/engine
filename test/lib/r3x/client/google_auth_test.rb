# frozen_string_literal: true

require "test_helper"

module R3x
  module Client
    class GoogleAuthTest < ActiveSupport::TestCase
      test "resolve_scope loads gmail constants lazily" do
        scope = GoogleAuth.resolve_scope("gmail.send")

        assert_equal ::Google::Apis::GmailV1::AUTH_GMAIL_SEND, scope
      end

      test "from_env resolves scope aliases and loads credentials from env" do
        R3x::GemLoader.require("googleauth")
        GoogleAuth.expects(:require_googleauth!).once

        token_request = stub_request(:post, "https://oauth2.googleapis.com/token")
          .with(body: {
            "client_id"     => "client-id",
            "client_secret" => "client-secret",
            "refresh_token" => "refresh-token",
            "grant_type"    => "refresh_token",
          })
          .to_return_json(body: { access_token: "access-token", expires_in: 3600 })

        with_env(
          "GOOGLE_CLIENT_ID_TESTPROJ"     => "client-id",
          "GOOGLE_CLIENT_SECRET_TESTPROJ" => "client-secret",
          "GOOGLE_REFRESH_TOKEN_TESTPROJ" => "refresh-token",
        ) do
          auth = GoogleAuth.from_env(project: "TESTPROJ", scope: "gmail.send")

          assert_equal "access-token", auth.access_token
          assert_equal [::Google::Apis::GmailV1::AUTH_GMAIL_SEND], auth.scope
        end

        assert_requested token_request, times: 1
      end

      test "resolve_scope resolves translate alias directly" do
        scope = GoogleAuth.resolve_scope("translate")

        assert_equal "https://www.googleapis.com/auth/cloud-translation", scope
      end

      test "resolve_scope returns raw value for unknown aliases" do
        assert_equal "https://example.test/scope", GoogleAuth.resolve_scope("https://example.test/scope")
      end
    end
  end
end
