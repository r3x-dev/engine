# frozen_string_literal: true

require "webmock"
require "httpx/adapters/webmock"

# Simulate a token loaded at application boot, after Bundler captured the environment.
ENV["DISCORD_BOT_TOKEN"] = "test"
WebMock.enable!
WebMock.disable_net_connect!

module Workflows
  class RestartInbox < R3x::Workflow::Base
    self.max_resumptions = 0

    trigger :discord_message, key: :images, channel_id: "42", attachments: :images, run_per: :message

    def run
      step(:prepare) { puts "Preparing inbox message" }
      step(:finish) { puts "Processed inbox message #{ctx.trigger.payload.fetch('message_id')}" }
    end
  end
end

url = "https://discord.com/api/v10/channels/42/messages"
headers = { "Content-Type" => "application/json" }
WebMock.stub_request(:get, url).with(query: { limit: 1 }).to_return do
  puts "Reading inbox head"
  { headers:, body: '[{"id":"100","channel_id":"42"}]' }
end
WebMock.stub_request(:get, url).with(query: { limit: 100, after: "100" }).to_return(
  headers:, body: MultiJSON.generate([{
    id: "101", channel_id: "42", author: { id: "1" }, content: "",
    attachments: [{ id: "20", content_type: "image/png" }]
  }])
)
