# frozen_string_literal: true

# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += %i[passw email secret token _key crypt salt certificate otp ssn cvv cvc]

# Solid Queue writes serialized arguments on enqueue and when releasing blocked jobs.
# SQL can contain literal values, which bypass Rails' bind parameter filters.
ActiveRecord::LogSubscriber::IGNORE_PAYLOAD_NAMES.concat(["SolidQueue::Job Create", "SolidQueue::Job Update"])
