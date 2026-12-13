# frozen_string_literal: true

module R3x
  module Triggers
    class DiscordMessage < Base
      attr_reader :channel_id

      validates :key, presence: true
      validates :channel_id, format: { with: Client::Discord::Messages::SNOWFLAKE }
      validate do
        errors.add(:attachments, :inclusion) unless attachments == :images
        errors.add(:run_per, :inclusion) unless %i[message attachment].include?(run_per)
      end

      def initialize(key: nil, channel_id: nil, attachments: nil, run_per: nil)
        @channel_id = channel_id.to_s
        super(:discord_message, key:, channel_id: @channel_id, attachments:, run_per:)
      end

      def sensitive_payload?
        true
      end

      def payloads(message, allowed_author_ids:)
        return [] unless message.fetch("channel_id") == channel_id
        return [] if message["webhook_id"]

        author = message.fetch("author")
        return [] if author["bot"]

        author_id = author.fetch("id")
        raise ArgumentError, "Invalid Discord author ID" unless Client::Discord::Messages.snowflake?(author_id)

        content = message.fetch("content")
        raise ArgumentError, "Invalid Discord message content" unless content.is_a?(String)
        return [] unless allowed_author_ids.include?(author_id)

        originals = message.fetch("attachments")
        id_counts = originals.pluck("id").tally
        images = originals.filter_map do |attachment|
          next unless attachment["content_type"]&.start_with?("image/")

          id = attachment["id"]
          unless Client::Discord::Messages.snowflake?(id) && id_counts[id] == 1
            raise ArgumentError, "Discord image attachment IDs must be valid and unique"
          end

          { "id" => id }
        end
        return [] if images.empty?

        payload = {
          "channel_id" => channel_id,
          "message_id" => message.fetch("id"),
          "content"    => content,
        }
        case run_per
        when :message
          [payload.merge("attachments" => images)]
        when :attachment
          images.map { |image| payload.merge("attachments" => [image]) }
        else
          raise ArgumentError, "Unsupported Discord run_per: #{run_per.inspect}"
        end
      end

      private

      def attachments
        options.fetch(:attachments)
      end

      def run_per
        options.fetch(:run_per)
      end
    end
  end
end
