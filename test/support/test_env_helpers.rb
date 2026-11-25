# frozen_string_literal: true

module TestEnvHelpers
  def with_env(values)
    previous = values.keys.to_h { |key| [key, ENV[key]] }

    begin
      ENV.update(values)
      yield
    ensure
      ENV.update(previous)
    end
  end
end
