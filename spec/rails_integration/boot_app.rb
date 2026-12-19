# frozen_string_literal: true

# Boots a minimal Rails app with NextStation and prints what the Railtie did, as JSON on the last line.
# It runs in its own process (see railtie_spec.rb) so Rails never leaks into the rest of the suite.
require 'json'
require 'stringio'
require 'tmpdir'
require 'rails'
require 'active_record/railtie'
require 'next_station'

LOG = StringIO.new
SETTING = ENV.fetch('NEXT_STATION_RAILS_LOGGER', 'true') == 'true'

class ProbeApp < Rails::Application
  config.root = Dir.mktmpdir
  config.eager_load = false
  config.logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(LOG))
  config.filter_parameters += %i[passw email]
  config.secret_key_base = 'probe'
  config.next_station.rails_logger = SETTING
end
Rails.env = 'production'
ProbeApp.initialize!

class CreateUser < NextStation::Operation
  process { step :go }
  def go(state) = state.tap { state[:result] = :ok }
end

events = []
ActiveSupport::Notifications.subscribe(/\.next_station\z/) { |name, *, payload| events << [name, payload[:params]] }
Rails.logger.tagged('req-42') { CreateUser.new.call({ email: 'a@b.c', name: 'Ann' }) }

puts JSON.generate(
  railtie_loaded: defined?(NextStation::Railtie) ? true : false,
  controller_loaded: defined?(NextStation::Controller) ? true : false,
  logger_is_rails_logger: NextStation.config.logger.equal?(Rails.logger),
  environment: NextStation.config.environment.current,
  transaction_adapter: NextStation.config.transaction_adapter.class.name,
  log_lines: LOG.string.lines.map(&:chomp),
  events: events
)
