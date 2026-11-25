# frozen_string_literal: true

require "test_helper"

module R3x
  module Client
    module Google
      class GmailTest < ActiveSupport::TestCase
        test "deliver sends encoded message and returns the Gmail response" do
          requests = stub_successful_delivery

          with_real_delivery do
            result = deliver_message
            raw_message = delivered_raw(requests)

            assert_equal 1, requests.size
            assert_equal "Bearer test-token", requests.fetch(0).headers.fetch("Authorization")
            assert_instance_of Delivery, result
            assert_predicate result, :delivered?
            assert_instance_of ::Google::Apis::GmailV1::Message, result.message
            assert_equal "message-123", result.message.id
            assert_equal "thread-123", result.message.thread_id
            assert_equal ["SENT"], result.message.label_ids
            assert_includes raw_message, "To: recipient@example.com"
            assert_includes raw_message, "Subject: Hello"
            assert_includes raw_message, "Body"
            assert_nil Mail.read_from_string(raw_message)["List-ID"]
          end
        end

        test "deliver rejects unsupported or duplicate headers before loading Gmail credentials" do
          list_id = "<notices.example.com>"
          invalid_headers = [
            [nil, /expected a hash/],
            [{ "Subject" => "Override" }, /unsupported.*Subject/i],
            [{ "X-Example" => "Unknown" }, /unsupported.*X-Example/i],
            [{ "List-ID" => list_id, "list-id" => list_id }, /duplicate.*list-id/i],
          ]
          R3x::Client::GoogleAuth.expects(:from_env).never

          with_env("R3X_GMAIL_DRY_RUN" => "false") do
            invalid_headers.each do |headers, message|
              error = assert_raises(ArgumentError) { deliver_message(headers:) }
              assert_match(message, error.message)
            end
          end
        end

        test "deliver rejects invalid list identifiers before loading Gmail credentials" do
          invalid_values = [
            nil,
            false,
            "",
            "notices.example.com",
            "<notices>",
            "<notices..example.com>",
            "<notices @example.com>",
            "<news.=?UTF-8?Q?=3C?=.com>",
            "<#{"a" * 244}.example.com>",
            "Bad, name <notices.example.com>",
            "News\r\nX-Test: value <notices.example.com>",
          ]
          R3x::Client::GoogleAuth.expects(:from_env).never

          with_env("R3X_GMAIL_DRY_RUN" => "false") do
            invalid_values.each do |list_id|
              error = assert_raises(ArgumentError) do
                deliver_message(headers: { "List-ID" => list_id })
              end
              assert_match(/List-ID/, error.message)
            end
          end
        end

        test "deliver returns dry_run mode without sending when dry run is active" do
          request = stub_request(:post, "https://gmail.googleapis.com/gmail/v1/users/me/messages/send")

          with_env("R3X_GMAIL_DRY_RUN" => "true") do
            result = nil
            output = capture_logged_output do
              result = Gmail.new(project: "TEST_APP").deliver(
                to: "recipient@example.com",
                subject: "Hello",
                body: "Private plain body",
                html_body: "<p>Private HTML body</p>",
                headers: { "List-ID" => '"Example, Inc." <notices.example.com>' },
                attachments: [{ filename: "report.txt", content: "private attachment" }],
              )
            end

            assert_instance_of Delivery, result
            assert_predicate result, :dry_run?
            assert_nil result.message
            assert_not_requested request
            assert_includes output, "DRY-RUN"
            assert_includes output, "action=deliver"
            assert_includes output, "to=recipient@example.com"
            assert_includes output, "subject=Hello"
            assert_includes output, "body_length=18"
            assert_includes output, "html_body_length=24"
            assert_includes output, 'body_preview=\"<p>Private HTML body</p>\"'
            assert_includes output, "attachments=1"
            assert_not_includes output, "private attachment"
          end
        end

        test "deliver sends multipart alternative message with html body" do
          requests = stub_successful_delivery

          with_real_delivery do
            Gmail.new(project: "TEST_APP").deliver(
              to: "recipient@example.com",
              subject: "Hello",
              body: "Plain body",
              html_body: "<p><a href=\"https://example.test\">HTML body</a></p>",
            )

            message = Mail.read_from_string(delivered_raw(requests))

            assert_predicate message, :multipart?
            assert_equal "Plain body", message.text_part.decoded
            assert_includes message.html_part.decoded, "<a href=\"https://example.test\">HTML body</a>"
          end
        end

        test "deliver groups alternative bodies separately from attachments" do
          requests = stub_successful_delivery
          html = '<p><a href="https://example.test/add_event/#prefill=event">Rever evento</a></p>'

          with_real_delivery do
            Gmail.new(project: "TEST_APP").deliver(
              to: "recipient@example.com",
              subject: "Review required",
              body: "Review the poster",
              html_body: html,
              headers: { "lIsT-iD" => "Example notices <notices.example.com>" },
              attachments: [{ filename: "poster.png", content: "poster bytes" }],
            )
          end

          message = Mail.read_from_string(delivered_raw(requests))

          assert_equal "Example notices <notices.example.com>", message["List-ID"].value
          assert_equal "multipart/mixed", message.mime_type
          assert_equal %w[multipart/alternative image/png], message.parts.map(&:mime_type)
          alternatives, poster = message.parts

          assert_equal %w[text/plain text/html], alternatives.parts.map(&:mime_type)
          assert_equal "Review the poster", alternatives.text_part.decoded
          assert_equal html, alternatives.html_part.decoded
          assert_predicate poster, :attachment?
          assert_equal "poster.png", poster.filename
          assert_equal "poster bytes", poster.decoded
        end

        test "deliver sends plain text alongside attachments" do
          requests = stub_successful_delivery
          list_id = "<#{"a" * 243}.example.com>"

          with_real_delivery do
            Gmail.new(project: "TEST_APP").deliver(
              to: "recipient@example.com",
              subject: "Review required",
              body: "Review the poster",
              headers: { "List-ID" => list_id },
              attachments: [{ filename: "poster.png", content: "poster bytes" }],
            )
          end

          raw_message = delivered_raw(requests)
          message = Mail.read_from_string(raw_message)

          assert_match(/^list-id: #{Regexp.escape(list_id)}\r?$/i, raw_message)
          assert_equal "multipart/mixed", message.mime_type
          assert_equal %w[text/plain image/png], message.parts.map(&:mime_type)
          text, poster = message.parts

          assert_equal "Review the poster", text.decoded
          assert_predicate poster, :attachment?
        end

        [[500, "backendError"], [503, "backendError"], [429, "rateLimitExceeded"],
          [403, "userRateLimitExceeded"], [408, "requestTimeout"]].each do |status, reason|
          test "deliver exposes transient Gmail error for #{status} #{reason}" do
            with_real_delivery do
              request = stub_request(:post, "https://gmail.googleapis.com/gmail/v1/users/me/messages/send")
                        .to_return(status:, body: { error: { message: reason, errors: [{ reason: }] } }.to_json,
                          headers: { "Content-Type" => "application/json" })

              error = assert_raises(Gmail::TransientError) { deliver_message }

              assert_kind_of ::Google::Apis::Error, error.cause
              assert_equal status, error.cause.status_code
              assert_requested request, times: 1
            end
          end
        end

        test "deliver exposes transient Gmail transport errors" do
          with_real_delivery do
            request = stub_request(:post, "https://gmail.googleapis.com/gmail/v1/users/me/messages/send").to_timeout

            error = assert_raises(Gmail::TransientError) { deliver_message }

            assert_kind_of ::Google::Apis::TransmissionError, error.cause
            assert_requested request, times: 1
          end
        end

        [400, 401, 403].each do |status|
          test "deliver preserves permanent Gmail error for #{status}" do
            R3x::Client::GoogleAuth.require_gmail!

            with_real_delivery do
              stub_request(:post, "https://gmail.googleapis.com/gmail/v1/users/me/messages/send")
                .to_return(status:, body: { error: { message: "denied" } }.to_json,
                  headers: { "Content-Type" => "application/json" })
              error_class = status == 401 ? ::Google::Apis::AuthorizationError : ::Google::Apis::ClientError

              error = assert_raises(error_class) { deliver_message }

              assert_equal status, error.status_code
            end
          end
        end

        [{}, { id: nil }, { id: "" }, { id: " \t" }, { id: 123 }].each do |response_body|
          test "deliver rejects invalid Gmail receipt #{response_body.inspect}" do
            with_real_delivery do
              request = stub_request(:post, "https://gmail.googleapis.com/gmail/v1/users/me/messages/send")
                .to_return(status: 200, body: response_body.to_json,
                  headers: { "Content-Type" => "application/json" })

              assert_raises(ArgumentError) { deliver_message }
              assert_requested request, times: 1
            end
          end
        end

        private

        def stub_successful_delivery
          requests = []
          stub_request(:post, "https://gmail.googleapis.com/gmail/v1/users/me/messages/send")
            .to_return do |request|
              requests << request
              { status: 200, body: { id: "message-123", threadId: "thread-123", labelIds: ["SENT"] }.to_json,
                headers: { "Content-Type" => "application/json" } }
            end
          requests
        end

        def delivered_raw(requests)
          Base64.urlsafe_decode64(MultiJSON.parse(requests.fetch(0).body).fetch("raw"))
        end

        def with_real_delivery(&)
          R3x::Client::GoogleAuth.stubs(:from_env).with(project: "TEST_APP", scope: "gmail.send").returns("test-token")
          with_env("R3X_GMAIL_DRY_RUN" => "false", &)
        end

        def deliver_message(headers: {})
          Gmail.new(project: "TEST_APP").deliver(to: "recipient@example.com", subject: "Hello", body: "Body", headers:)
        end
      end
    end
  end
end
