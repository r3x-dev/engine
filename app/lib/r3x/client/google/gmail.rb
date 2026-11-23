# frozen_string_literal: true

module R3x
  module Client
    module Google
      class Gmail
        include R3x::Concerns::Logger

        # RFC 2919 uses RFC 2822 atoms and quoted words. Mail handles header folding.
        LIST_ID_ATOM = /[A-Za-z0-9!\#$%&'*+\/=?^_`{|}~-]+/
        LIST_ID_WORD = /(?:#{LIST_ID_ATOM}|"(?:[ \t\x21\x23-\x5b\x5d-\x7e]|\\[ -~])*")/
        HEADER_PATTERNS = {
          "list-id" => /
            \A
            # Mail decodes RFC 2047 words before folding and may change the list identifier.
            # Reject the encoded-word introducer "=?". A standalone "=" is allowed.
            (?!.*=\?)
            (?:#{LIST_ID_WORD}(?:[ \t]+#{LIST_ID_WORD})*[ \t]*)?
            <(?=[^>]{1,255}>\z)#{LIST_ID_ATOM}(?:\.#{LIST_ID_ATOM})+>
            \z
          /x,
        }.freeze

        def initialize(project:)
          @project = project
        end

        def deliver(to:, subject:, body:, html_body: nil, attachments: [], headers: {})
          headers = validate_headers!(headers)

          if R3x::Policy.dry_run_for(:gmail)
            body_preview = (html_body.presence || body).to_s.first(200).inspect

            logger.info(
              "[DRY-RUN] action=deliver to=#{Array(to).join(',').squish} subject=#{subject.to_s.squish} " \
                "body_length=#{body.to_s.bytesize} html_body_length=#{html_body.to_s.bytesize} " \
                "body_preview=#{body_preview} attachments=#{attachments.size}",
            )

            return Delivery.new(status: :dry_run)
          end

          service = build_service

          begin
            result = service.send_user_message(
              "me", # The user's email address. The special value `me` can be used to indicate the
              ::Google::Apis::GmailV1::Message.new(raw: raw_message(to:, subject:, body:, html_body:, attachments:, headers:)),
            )
          rescue ::Google::Apis::ServerError, ::Google::Apis::RateLimitError,
            ::Google::Apis::TransmissionError, ::Google::Apis::RequestTimeOutError => error
            raise TransientError, error.message
          end

          unless result.id.is_a?(String) && result.id.present?
            raise ArgumentError, "Gmail response must contain a nonblank message id"
          end

          Delivery.new(status: :delivered, message: result)
        end

        private

        attr_reader :project

        def validate_headers!(headers)
          raise ArgumentError, "Invalid Gmail headers: expected a hash" unless headers.is_a?(Hash)

          headers.each_with_object({}) do |(name, value), validated|
            key = name.downcase if name.is_a?(String) && name.ascii_only?
            pattern = HEADER_PATTERNS[key]
            raise ArgumentError, "Unsupported Gmail header: #{name.inspect}" unless pattern
            raise ArgumentError, "Duplicate Gmail header: #{name.inspect}" if validated.key?(key)

            R3x::Validators::MailHeaderValue.validate!(value, header_name: name)
            raise ArgumentError, "Invalid #{name}: value does not match the expected header format" unless pattern.match?(value)

            validated[key] = value
          end
        end

        def build_service
          R3x::Client::GoogleAuth.require_gmail!

          ::Google::Apis::GmailV1::GmailService.new.tap { |service| service.authorization = R3x::Client::GoogleAuth.from_env(project:, scope: "gmail.send") }
        end

        def raw_message(to:, subject:, body:, html_body:, attachments:, headers:)
          R3x::GemLoader.require("mail")

          Mail.new.tap do |mail|
            mail.charset = "UTF-8"
            mail.to = to
            mail.subject = subject
            mail.headers(headers)

            if html_body.present?
              alternatives = attachments.empty? ? mail : Mail::Part.new
              alternatives.text_part = Mail::Part.new do |part|
                part.content_type = "text/plain; charset=UTF-8"
                part.body = body
              end
              alternatives.html_part = Mail::Part.new do |part|
                part.content_type = "text/html; charset=UTF-8"
                part.body = html_body
              end
              mail.add_part(alternatives) if attachments.any?
            elsif attachments.any?
              mail.text_part = Mail::Part.new do |part|
                part.content_type = "text/plain; charset=UTF-8"
                part.body = body
              end
            else
              mail.body = body
            end

            attachments.each { |attachment| mail.add_file(filename: attachment[:filename], content: attachment[:content]) }
          end.to_s
        end
      end
    end
  end
end
