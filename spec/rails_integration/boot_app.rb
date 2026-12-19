# frozen_string_literal: true

# Boots a minimal Rails app with NextStation and prints what the Railtie did, as JSON on the last line.
# It runs in its own process (see railtie_spec.rb) so Rails never leaks into the rest of the suite.
require 'fileutils'
require 'json'
require 'stringio'
require 'tmpdir'
require 'rails'
require 'active_record/railtie'
require 'next_station'

LOG = StringIO.new
SETTING = ENV.fetch('NEXT_STATION_RAILS_LOGGER', 'true') == 'true'

ROOT = Dir.mktmpdir
# The app's own locale file: it must override the gem's Spanish validation message.
FileUtils.mkdir_p(File.join(ROOT, 'config/locales'))
File.write(File.join(ROOT, 'config/locales/es.yml'), <<~YAML)
  es:
    next_station_validations:
      errors:
        filled?: "es obligatorio"
    next_station:
      errors:
        sign_up:
          email_taken: "Ya existe una cuenta con %{email}"
YAML

class ProbeApp < Rails::Application
  config.root = ROOT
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

class SignUp < NextStation::Operation
  errors { error_type(:email_taken) { message en: 'Email %{email} is taken' } }
  validate_with { params { required(:email).filled(:string) } }
  process do
    step :validation
    step :taken
  end
  def taken(state) = error!(type: :email_taken, msg_keys: { email: state.params[:email] })
end

events = []
ActiveSupport::Notifications.subscribe(/\.next_station\z/) { |name, *, payload| events << [name, payload[:params]] }
Rails.logger.tagged('req-42') { CreateUser.new.call({ email: 'a@b.c', name: 'Ann' }) }
log_lines = LOG.string.lines.map(&:chomp)
captured_events = events.dup

# Runs after the snapshot above, so the logging checks only see CreateUser.
i18n_report = I18n.with_locale(:es) do
  invalid = SignUp.new.call({ email: '' }).error
  taken = SignUp.new.call({ email: 'a@b.c' }).error
  { validation_details: invalid.details, taken_message: taken.message, taken_message_en: taken.message(:en) }
end

puts JSON.generate(
  railtie_loaded: defined?(NextStation::Railtie) ? true : false,
  controller_loaded: defined?(NextStation::Controller) ? true : false,
  logger_is_rails_logger: NextStation.config.logger.equal?(Rails.logger),
  environment: NextStation.config.environment.current,
  transaction_adapter: NextStation.config.transaction_adapter.class.name,
  log_lines: log_lines,
  events: captured_events,
  i18n: NextStation.config.i18n,
  **i18n_report
)
