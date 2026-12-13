# frozen_string_literal: true

require "timeout"

module R3x
  module Client
    class Discord::Messages
      PAGE_SIZE = 100
      SNOWFLAKE = /\A[1-9][0-9]*\z/
      FALLBACK_RETRY_DELAY = 60
      private_constant :FALLBACK_RETRY_DELAY

      def self.snowflake?(id)
        id.is_a?(String) && SNOWFLAKE.match?(id)
      end

      def initialize
        @connection = HTTPX.with(headers: {
          "Authorization" => "Bot #{R3x::Env.fetch!("DISCORD_BOT_TOKEN")}",
          "User-Agent"    => "DiscordBot (https://github.com/r3x-dev/engine, 1.0)",
        })
        @channel_deadlines = {}
        @global_deadline = 0
      end

      def page(channel_id, limit: PAGE_SIZE, after: nil)
        wait_until = [@global_deadline, @channel_deadlines.fetch(channel_id, 0)].max
        if wait_until > monotonic_time
          raise RetryLater, "Discord rate limit reset is pending"
        end

        params = { limit: }
        params[:after] = after if after
        response = fetch_page(channel_id, params)
        validate_page(response.json, channel_id:, limit:, after:)
      rescue JSON::ParserError, MultiJSON::ParseError => error
        raise error, "Discord returned invalid JSON", cause: nil
      rescue HTTPX::HTTPError => error
        unless [408, 429].include?(error.status) || (500..599).cover?(error.status)
          raise error, "Discord returned HTTP #{error.status}", cause: nil
        end

        defer_rate_limited_request(channel_id, error.response) if error.status == 429
        raise RetryLater, "Discord returned HTTP #{error.status}"
      rescue HTTPX::TLSError => error
        raise unless error.message.match?(/unexpected eof while reading|connection reset by peer/i)

        raise RetryLater, error.message
      rescue HTTPX::Connection::HTTP2::GoawayError => error
        raise if error.unrecoverable?

        raise RetryLater, error.message
      rescue IOError, SocketError, HTTPX::TimeoutError, HTTPX::ConnectionError, HTTPX::ResolveError,
        HTTPX::Connection::HTTP2::RstStreamError, HTTPX::Connection::HTTP2::PingError, ::HTTP2::Error::ConnectionClosed, ::HTTP2::Error::ProtocolError,
        Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::ECONNABORTED, Errno::EPIPE, Errno::ETIMEDOUT,
        Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::ENETDOWN, Errno::EHOSTDOWN => error
        raise RetryLater, error.message
      end

      private

      attr_reader :connection

      def fetch_page(channel_id, params)
        request = connection.build_request("GET", "https://discord.com/api/v10/channels/#{channel_id}/messages", params:)
        # Record the reset as soon as headers arrive, even if the body times out or fails to decode.
        request.on(:response_started) do |response|
          next if response.is_a?(HTTPX::ErrorResponse) || response.status == 429

          if (reset_after = bucket_reset_delay(response))
            @channel_deadlines[channel_id] = monotonic_time + reset_after
          end
        end
        # HTTPX starts total_request_timeout after DNS resolution.
        response = Timeout.timeout(10) { connection.request(request) }
        # A failed body read can still carry a 429 and its rate limit headers.
        response.response&.raise_for_status if response.is_a?(HTTPX::ErrorResponse)
        response.raise_for_status
      rescue Timeout::Error, Zlib::BufError, Zlib::DataError, Zlib::NeedDict, HTTPX::Parser::Error => error
        # The inflater can raise directly. HTTPX may wrap the partial response on abort.
        partial = request.response
        partial = partial.response if partial.is_a?(HTTPX::ErrorResponse)
        partial&.raise_for_status
        raise RetryLater, "Discord request timed out" if error.is_a?(Timeout::Error)

        raise RetryLater, "Discord returned an invalid HTTP response (#{error.class})", cause: nil
      end

      def validate_page(messages, channel_id:, limit:, after:)
        raise ArgumentError, "Discord response must contain a page of messages" unless messages.is_a?(Array) && messages.size <= limit

        previous = nil
        lower_bound = after.to_i
        messages.each do |message|
          unless message.is_a?(Hash) && message["channel_id"] == channel_id
            raise ArgumentError, "Discord message page does not match the requested channel"
          end

          id = message["id"]
          unless self.class.snowflake?(id) && id.to_i > lower_bound && (!previous || previous > id.to_i)
            raise ArgumentError, "Discord message page contains invalid or out-of-order IDs"
          end
          previous = id.to_i
        end
        messages
      end

      def defer_rate_limited_request(channel_id, response)
        headers = response.headers
        body = rate_limit_body(response)
        scope = rate_limit_scope(headers, body["global"])
        delay = [
          retry_after_header(headers["retry-after"]),
          rate_limit_seconds(body["retry_after"]),
          bucket_reset_delay(response),
        ].compact.max
        reset_at = monotonic_time + (delay || FALLBACK_RETRY_DELAY)

        if scope == :channel
          @channel_deadlines[channel_id] = reset_at
        else
          @global_deadline = reset_at
        end

        retry_after = delay ? "#{delay}s" : "#{FALLBACK_RETRY_DELAY}s (fallback for missing or invalid delay)"
        raise RetryLater, "Discord returned HTTP 429 scope=#{scope} retry_after=#{retry_after}"
      end

      def rate_limit_body(response)
        return {} unless response.content_type.mime_type == "application/json"

        body = response.json
        body.is_a?(Hash) ? body : {}
      rescue JSON::ParserError, MultiJSON::ParseError
        {}
      end

      def rate_limit_scope(headers, global)
        scope = headers["x-ratelimit-scope"]
        return :global if global == true || scope == "global" || headers["x-ratelimit-global"] == "true"
        return :channel if global == false || scope == "user" || scope == "shared"

        :unknown
      end

      def retry_after_header(value)
        return unless value

        rate_limit_seconds(value) || [Time.httpdate(value) - Time.current, 0].max
      rescue ArgumentError
        nil
      end

      def bucket_reset_delay(response)
        headers = response.headers
        remaining = headers["x-ratelimit-remaining"]
        return unless remaining == "0" || (remaining.nil? && response.status == 429)

        delay = rate_limit_seconds(headers["x-ratelimit-reset-after"])
        return delay if delay

        if (reset_at = rate_limit_seconds(headers["x-ratelimit-reset"]))
          rate_limit_seconds(reset_at - Time.current.to_f)
        elsif headers["x-ratelimit-reset-after"] && response.status < 400
          raise ArgumentError, "Invalid Discord rate limit delay"
        end
      end

      def rate_limit_seconds(value)
        seconds = Float(value, exception: false)
        seconds if seconds&.finite? && seconds >= 0
      end

      def monotonic_time
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end
end
