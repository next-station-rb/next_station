# frozen_string_literal: true

# Entry point of the optional RuboCop plugin. It is never loaded by `require 'next_station'`, so the gem
# itself does not depend on RuboCop. Enable it in an app's .rubocop.yml:
#
#   plugins:
#     - next_station:
#         require_path: rubocop/next_station
require 'rubocop'

require_relative 'next_station/plugin'
require_relative 'cop/next_station/operation_class'
require_relative 'cop/next_station/operation_layout'
require_relative 'cop/next_station/redefined_operation_macro'
require_relative 'cop/next_station/publish_log'
require_relative 'cop/next_station/dry_operation_parent'
require_relative 'cop/next_station/hardcoded_dependency'
