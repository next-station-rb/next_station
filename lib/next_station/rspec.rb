# frozen_string_literal: true

require 'rspec/core'
require 'rspec/expectations'
require 'next_station'
require_relative 'testing/fake_operation'
require_relative 'testing/log_capture'
require_relative 'testing/helpers'
require_relative 'testing/describe'
require_relative 'testing/matchers'
require_relative 'testing/missing_messages'

# Matchers and helpers for testing operations with RSpec. Opt in from spec/spec_helper.rb (or rails_helper.rb):
#
#   require "next_station/rspec"
#
# The install generators add that line when they find RSpec.
RSpec.configure do |config|
  config.include NextStation::Testing::Matchers
  config.include NextStation::Testing::Helpers
end
