# frozen_string_literal: true

module R3x
  module GoodJobShutdown
    def self.timeout
      Integer(Env.fetch("GOOD_JOB_SHUTDOWN_TIMEOUT") || 900)
    end
  end
end
