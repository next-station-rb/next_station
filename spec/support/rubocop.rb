# frozen_string_literal: true

require 'yaml'
require 'rubocop'
require 'rubocop/rspec/support'
require 'rubocop/next_station'

# The default configuration of a NextStation cop, as the plugin ships it.
module NextStationCopConfig
  def self.for(cop_name)
    YAML.safe_load_file(RuboCop::NextStation::Plugin::CONFIG_PATH).fetch(cop_name)
  end
end
