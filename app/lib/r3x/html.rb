# frozen_string_literal: true

module R3x
  module Html
    def self.to_text(html)
      R3x::GemLoader.require("nokogiri")
      Nokogiri::HTML.fragment(html.to_s).text.gsub(/\s+/, " ").strip
    end
  end
end
