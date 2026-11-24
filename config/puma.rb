# frozen_string_literal: true

require_relative "../lib/r3x/env"

# This configuration file will be evaluated by Puma. The top-level methods that
# are invoked here are part of Puma's configuration DSL. For more information
# about methods provided by the DSL, see https://puma.io/puma/Puma/DSL.html.
#
# Puma starts a configurable number of processes (workers) and each process
# serves each request in a thread from an internal thread pool.
#
# You can control the number of workers using ENV["WEB_CONCURRENCY"]. You
# should only set this value when you want to run 2 or more workers. The
# default is already 1. You can set it to `auto` to automatically start a worker
# for each available processor.
#
# The ideal number of threads per worker depends both on how much time the
# application spends waiting for IO operations and on how much you wish to
# prioritize throughput over latency.
#
# As a rule of thumb, increasing the number of threads will increase how much
# traffic a given process can handle (throughput), but due to CRuby's
# Global VM Lock (GVL) it has diminishing returns and will degrade the
# response time (latency) of the application.
#
# The default is set to 3 threads as it's deemed a decent compromise between
# throughput and latency for the average Rails application.
#
# Any libraries that use a connection pool or another resource pool should
# be configured to provide at least as many connections as the number of
# threads. This includes Active Record's `pool` parameter in `database.yml`.
threads_count = ENV.fetch("RAILS_MAX_THREADS", 3)
threads threads_count, threads_count

solid_queue_in_puma = R3x::Env.fetch_boolean("SOLID_QUEUE_IN_PUMA", true)

# Specifies the `port` that Puma will listen on to receive requests; default is 3000.
port ENV.fetch("PORT", 3000)

# Allow puma to be restarted by `bin/rails restart` command.
plugin :tmp_restart

# Run the Solid Queue supervisor inside Puma unless this is an explicit web-only process.
if solid_queue_in_puma
  plugin :solid_queue
  mode = ENV.fetch("SOLID_QUEUE_SUPERVISOR_MODE", "fork")
  raise ArgumentError, "SOLID_QUEUE_SUPERVISOR_MODE must be fork or async" unless %w[fork async].include?(mode)

  solid_queue_mode mode

  # In fork mode the plugin stops Puma with SIGINT regardless of the supervisor's exit status.
  # Check for a reported Discord failure after the plugin has finished shutting down.
  failure_reader, failure_writer = IO.pipe
  Rails.application.config.x.discord_polling.failure_writer = failure_writer
  puma_pid = Process.pid
  at_exit do
    exit(1) if Process.pid == puma_pid && failure_reader.read_nonblock(1, exception: false) == "!"
  end
end

# Specify the PID file. Defaults to tmp/pids/server.pid in development.
# In other environments, only set the PID file if requested.
pidfile ENV["PIDFILE"] if ENV["PIDFILE"]
