# frozen_string_literal: true

module R3x
  module Client
    class Apify
      include R3x::Concerns::Logger

      BASE_URL = "https://api.apify.com/v2"
      DEFAULT_API_KEY_ENV = "APIFY_API_KEY"

      def initialize(api_key_env: DEFAULT_API_KEY_ENV) # rubocop:disable R3x/NoSecureFetchInInitialize -- Actor calls use an authenticated session.
        api_key = R3x::Env.secure_fetch(api_key_env, prefix: "#{DEFAULT_API_KEY_ENV}_")
        @connection = HTTPX.with(
          timeout: { connect_timeout: 10, operation_timeout: 600 },
          headers: { "Authorization" => "Bearer #{api_key}" },
        )
      end

      def run_actor(actor_id, input: nil, **options)
        logger.debug { "run_actor #{actor_id}" }

        response = connection.post("#{BASE_URL}/acts/#{actor_id}/runs", json: input, params: options.compact).raise_for_status
        response.json.fetch("data")
      end

      def run_actor_sync_get_items(actor_id, input: nil, format: "json", clean: true, limit: nil, **options)
        logger.debug { "run_actor_sync_get_items #{actor_id}" }

        params = { format:, clean:, limit: }.merge(options).compact
        response = connection.post("#{BASE_URL}/acts/#{actor_id}/run-sync-get-dataset-items", json: input, params:).raise_for_status

        if response.headers["content-type"]&.include?("application/json")
          response.json
        else
          response.body.to_s
        end
      end

      def raw
        connection
      end

      private

      attr_reader :connection
    end
  end
end
