# frozen_string_literal: true

require 'json'
require 'open3'
require 'rbconfig'

# Runs the probes of the integration specs in their own Ruby process, so Rails and Hanami never leak into the rest
# of the suite.
module SpecSubprocess
  LIB = File.expand_path('../../lib', __dir__)
  # Each process starts a JVM on JRuby: --dev trades peak speed for startup, which is all a short probe needs.
  ENGINE_ENV = RUBY_ENGINE == 'jruby' ? { 'JRUBY_OPTS' => "#{ENV.fetch('JRUBY_OPTS', '')} --dev".strip } : {}
  # Where a batch runner prints the outcome of its commands, as JSON.
  RESULTS_MARKER = '__next_station_results__'
  REPORTS = {} # rubocop:disable Style/MutableConstant -- filled under LOCK
  LOCK = Mutex.new

  module_function

  # @return [Array(String, Process::Status)]
  def ruby(*args, env: {}, chdir: Dir.pwd)
    Open3.capture2e(ENGINE_ENV.merge(env), RbConfig.ruby, '-I', LIB, *args, chdir: chdir)
  end

  # The JSON report a probe script prints on its last line, run once per script and env for the whole suite: the
  # examples only read it.
  # @return [Hash]
  def report(script, env = {})
    LOCK.synchronize do
      REPORTS[[script, env]] ||= begin
        output, status = ruby(script, env: env)
        raise "#{File.basename(script)} failed:\n#{output}" unless status.success?

        # The child's output has no locale encoding to go by; the probes write UTF-8 (accented messages).
        JSON.parse(output.force_encoding(Encoding::UTF_8).lines.last).freeze
      end
    end
  end

  # Runs several commands of a batch runner (see the run_generators.rb scripts) in one process, each command an
  # Array of arguments.
  # @return [Array(Array(String, Boolean))] Each command's output and whether it succeeded.
  def batch(script, dir, commands)
    arguments = commands.flat_map { |command| [*command, '--then'] }[0...-1]
    output, = ruby(script, dir, *arguments)
    line = output.lines.reverse.find { |text| text.start_with?(RESULTS_MARKER) }
    raise "#{File.basename(script)} failed:\n#{output}" unless line

    JSON.parse(line.delete_prefix(RESULTS_MARKER)).map { |result| [result['output'], result['success']] }
  end

  # The batch side: splits ARGV into commands and runs each with its output captured.
  # @yieldparam command [Array<String>]
  def run_batch(arguments)
    commands = arguments.slice_when { |argument, _| argument == '--then' }.map { |part| part - ['--then'] }
    results = commands.map { |command| capture { yield command } }
    $stdout.puts "#{RESULTS_MARKER}#{JSON.generate(results)}"
  end

  # RuboCop with its defaults and the NextStation cops, on generated files, from the app's root as in an app (its
  # default excludes, spec/** and test/**, are relative to the root it finds by the Gemfile). Exits with its status.
  def rubocop(paths) # rubocop:disable Metrics/MethodLength -- mostly its config
    File.write('.rubocop-spec.yml', <<~YAML)
      plugins:
        - next_station:
            require_path: rubocop/next_station
      AllCops:
        NewCops: disable
        SuggestExtensions: false
    YAML
    File.write('Gemfile', "source 'https://rubygems.org'\n") unless File.exist?('Gemfile')
    require 'rubocop'
    exit RuboCop::CLI.new.run(['--config', '.rubocop-spec.yml', '--format', 'emacs', '--cache', 'false', *paths])
  end

  # @return [Boolean] Whether the output of {rubocop} holds offenses only (none is fine): anything else means it
  #   could not run, which must not pass for a clean result.
  def rubocop_ran?(output)
    output.lines.all? { |line| line.strip.empty? || line.match?(/: [CWEF]: /) }
  end

  # @return [Array<String>] The offenses in the output of {rubocop}.
  def offenses(output)
    output.lines.grep(/: [CWEF]: /)
  end

  def capture # rubocop:disable Metrics/MethodLength -- swaps and restores both streams
    out = $stdout
    err = $stderr
    $stdout = $stderr = buffer = StringIO.new
    success = begin
      yield
      true
    rescue SystemExit => e
      e.success?
    rescue StandardError, ScriptError => e
      buffer.puts("#{e.class}: #{e.message}", *e.backtrace&.first(5))
      false
    end
    { output: buffer.string, success: success }
  ensure
    $stdout = out
    $stderr = err
  end
end
