# frozen_string_literal: true

require 'hanami/cli'
require_relative 'generators'
require_relative 'hanami_cli/agent_files'
require_relative 'hanami_cli/agent_manifest'
require_relative 'hanami_cli/agent_note'
require_relative 'hanami_cli/agent_update'

module NextStation
  # `hanami next_station install` and `hanami next_station operation`, loaded when the `hanami` CLI runs inside an
  # app and NextStation is in the `:cli` group of the Gemfile (the CLI requires that group only):
  #
  #   gem "next_station", group: [:default, :cli]
  #
  # Files are written through the CLI's own file system, so it reports each one as Hanami's generators do.
  # @api private
  module HanamiCLI
    # A bad argument: the `hanami` executable prints the message and exits with status 1.
    class Error < ::Hanami::CLI::Error; end

    # The base operation of the app or of a slice, as `hanami next_station install` writes it.
    BASE_FILE = 'next_station_operation.rb'

    # Where `hanami next_station install` requires the RSpec helpers: hanami-rspec's spec_helper loads spec/support.
    RSPEC_SUPPORT_FILE = 'spec/support/next_station.rb'

    # The cops `hanami next_station install` enables, which the plugin leaves off.
    HANAMI_COPS = %w[NextStation/DryOperationParent NextStation/OperationBaseClass].freeze

    # Declares the examples of a command's help: dry-cli 2 (Hanami 3.1) takes them one by one with a description,
    # and warns about the Array that dry-cli 1 (Hanami 3.0) takes.
    module Examples
      private

      # @param descriptions [Hash{String => String}] What follows the command's name, and what it does.
      def describe_examples(descriptions)
        return descriptions.each { |arguments, text| example(arguments, text) } if Dry::CLI::VERSION.to_i >= 2

        width = descriptions.keys.map(&:size).max
        example(descriptions.map { |arguments, text| "#{arguments.ljust(width)}   (#{text})" })
      end
    end

    # What both commands need: the app's or the slice's root and namespace.
    module Paths
      private

      # @return [Array(String, String)] The directory of the code and the namespace module.
      def target(slice)
        return ['app', app.namespace.name] unless slice

        slice = inflector.underscore(slice)
        root = fs.join('slices', slice)
        raise Error, "There is no slice #{slice} (no #{root} directory)" unless fs.directory?(root)

        [root, inflector.camelize(slice)]
      end

      def app_base_class
        "#{app.namespace.name}::NextStationOperation" if fs.exist?(fs.join('app', BASE_FILE))
      end

      # @return [Boolean] Whether spec_helper.rb, or a file in spec/support, requires next_station/rspec.
      def rspec_helpers_required?
        ['spec/spec_helper.rb', *Dir.glob('spec/support/**/*.rb')].any? do |path|
          fs.exist?(path) && Generators.rspec_helpers_required?(fs.read(path))
        end
      end

      # The CLI names its output stream `stdout` since Hanami 3.1, and `out` in 3.0.
      def say(message)
        (respond_to?(:stdout, true) ? stdout : out).puts(message)
      end
    end

    # `hanami next_station install`: requires NextStation in config/app.rb, writes the base operation, includes
    # NextStation::Action in the base action, enables the cops in .rubocop.yml, requires NextStation's RSpec helpers
    # when the app uses RSpec, and writes a skill for coding agents (see {AgentFiles}).
    class Install < ::Hanami::CLI::Commands::App::Command
      extend Examples
      include Paths

      desc 'Set up NextStation in the app, or the base operation of a slice'

      option :slice, required: false, desc: 'Write the base operation of this slice only'
      option :skip_action, type: :flag, default: false, desc: 'Leave app/action.rb as it is'
      option :skip_rubocop, type: :flag, default: false, desc: 'Leave .rubocop.yml as it is'
      option :skip_rspec, type: :flag, default: false, desc: 'Leave spec/ as it is'
      option :skip_agents, type: :flag, default: false,
                           desc: 'Do not write the skill and the note in AGENTS.md'
      option :agents, type: :array, required: false,
                      desc: "Coding agents you use: #{AgentFiles::TOOLS.keys.join(', ')}. Only claude needs its " \
                            'own copy of the skill (default: those the app already uses)'
      option :update_agents, type: :flag, default: false,
                             desc: 'Overwrite the skill, after updating the gem for instance'

      describe_examples(
        '' => 'app/next_station_operation.rb, config/app.rb, app/action.rb, .rubocop.yml, spec/support, ' \
              '.agents, AGENTS.md',
        '--agents=claude' => 'Also .claude/skills',
        '--slice=admin' => 'slices/admin/next_station_operation.rb'
      )

      # rubocop:disable Metrics/ParameterLists -- the command's options
      def call(slice: nil, skip_action: false, skip_rubocop: false, skip_rspec: false, skip_agents: false,
               agents: nil, update_agents: false, **)
        # rubocop:enable Metrics/ParameterLists
        check_agents!(agents)
        root, namespace = target(slice)
        if slice
          create_base(root, namespace, app_base_class || 'NextStation::Operation')
          return
        end

        require_in_app_config
        create_base(root, namespace, 'NextStation::Operation')
        include_action unless skip_action
        enable_cops unless skip_rubocop
        require_rspec_helpers unless skip_rspec
        return if skip_agents

        write_agent_files(agents || used_agents, overwrite: update_agents)
        write_agent_notes(namespace, overwrite: update_agents)
      end

      private

      def check_agents!(names)
        unknown = Array(names) - AgentFiles::TOOLS.keys
        return if unknown.empty?

        raise Error, "Unknown agents: #{unknown.join(', ')}. Use: #{AgentFiles::TOOLS.keys.join(', ')}"
      end

      # @return [Array<String>] The coding agents whose files are already in the app.
      def used_agents
        AgentFiles::TOOLS.select { |_, tool| tool.markers.any? { |path| fs.exist?(path) } }.keys
      end

      # The app may have edited them, so existing ones are kept unless asked. The manifest lets {AgentUpdate} tell.
      def write_agent_files(names, overwrite:)
        manifest = AgentManifest.new(fs.pwd)
        AgentFiles.groups(names).each do |path, files|
          next skipped(path, 'already exists (--update-agents overwrites it)') if fs.exist?(path) && !overwrite

          files.each { |file, content| fs.write(file, content) }
          manifest.record(path, files)
        end
        fs.write(AgentManifest::PATH, manifest.to_s) if manifest.changed? && manifest.any?
      rescue JSON::ParserError
        raise Error, "#{AgentManifest::PATH} is not valid JSON: fix it, or delete it and use --update-agents"
      end

      def write_agent_notes(namespace, overwrite:)
        [AgentNote::MAIN_FILE, *AgentNote::OTHER_FILES.select { |path| fs.exist?(path) }].each do |path|
          content = fs.exist?(path) ? fs.read(path) : ''
          next skipped(path, 'already has the note on NextStation') if AgentNote.covered?(content) && !overwrite

          updated = AgentNote.add(content, namespace)
          fs.write(path, updated) unless updated == content
        end
      end

      def require_in_app_config
        path = fs.join('config', 'app.rb')
        content = fs.read(path)
        return skipped(path, 'already requires next_station') if content.match?(/^\s*require ["']next_station["']/)

        # Hanami does not Bundler.require the app's gems: the operations need it before they load.
        updated = content.sub(/^\s*require ["']hanami["'].*\n/) { |line| "#{line}require \"next_station\"\n" }
        updated = "require \"next_station\"\n#{content}" if updated == content
        fs.write(path, updated)
      end

      def create_base(root, namespace, parent)
        path = fs.join(root, BASE_FILE)
        return skipped(path, 'already exists') if fs.exist?(path)

        fs.write(path, <<~RUBY)
          # auto_register: false
          # frozen_string_literal: true

          #{Generators.nest(<<~CLASS, [namespace]).chomp}
            # The parent of the operations: plugins, dependencies, errors and rescue_from shared by all of them.
            class NextStationOperation < #{parent}
            end
          CLASS
        RUBY
      end

      # NextStation::Action goes after `include Dry::Monads[:result]`, which `hanami new` writes: included later,
      # its Success and Failure would shadow NextStation's in the actions' pattern matching.
      def include_action
        path = fs.join('app', 'action.rb')
        return skipped(path, 'not found') unless fs.exist?(path)

        content = fs.read(path)
        return skipped(path, 'already includes NextStation::Action') if content.include?('NextStation::Action')

        anchor = content.match(/^([ \t]*)include Dry::Monads\[[^\]]*\]\n/) ||
                 content.match(/^([ \t]*)class Action\b.*\n/)
        return skipped(path, 'has no Action class; include NextStation::Action by hand') unless anchor

        indent = anchor[0].start_with?("#{anchor[1]}class") ? "#{anchor[1]}  " : anchor[1]
        fs.write(path, content.sub(anchor[0]) { "#{anchor[0]}#{indent}include NextStation::Action\n" })
      end

      def enable_cops
        path = '.rubocop.yml'
        return skipped(path, 'not found, so the NextStation cops were not enabled') unless fs.exist?(path)

        content = fs.read(path)
        status, updated = Generators.enable_cops(content)
        return skipped(path, Generators::INLINE_PLUGINS_HINT) if status == :inline

        updated = HANAMI_COPS.reduce(updated) { |result, cop| enable_cop(result, cop) }
        return skipped(path, 'already enables the NextStation cops') if updated == content

        fs.write(path, updated)
      end

      # Off by default, because they only make sense in a Hanami app. An app that configures one keeps its choice.
      def enable_cop(content, cop)
        return content if content.include?(cop)

        "#{content.chomp}\n\n#{cop}:\n  Enabled: true\n"
      end

      def require_rspec_helpers
        helper = fs.join('spec', 'spec_helper.rb')
        return skipped(helper, 'not found (no RSpec), so next_station/rspec was not required') unless fs.exist?(helper)
        return skipped(helper, 'already requires next_station/rspec') if rspec_helpers_required?

        content = fs.read(helper)
        return fs.write(RSPEC_SUPPORT_FILE, "# frozen_string_literal: true\n\n#{Generators::RSPEC_REQUIRE}") \
          if content.include?('support/')

        # A spec_helper that does not load spec/support gets the line itself.
        fs.write(helper, Generators.require_rspec_helpers(content, after: %r{^require ["']hanami/prepare["'].*\n}).last)
      end

      def skipped(path, reason)
        say "Skipped #{path}: #{reason}"
      end
    end

    # `hanami next_station operation`: an operation in the order the NextStation/OperationLayout cop expects, and
    # its spec under spec/ (spec/slices/NAME/ for a slice), as hanami-rspec lays them out.
    class Operation < ::Hanami::CLI::Commands::App::Command
      extend Examples
      include Paths

      SPEC_TEMPLATE = File.expand_path('hanami_cli/operation_spec.rb.erb', __dir__)

      desc 'Generate a NextStation operation'

      argument :name, required: true, desc: 'Operation key, relative to app/ or to the slice (operations.users.add)'
      argument :params, type: :array, required: false, desc: 'Contract params: name[:type] (string by default)'

      option :slice, required: false, desc: 'Slice name'
      option :steps, type: :array, required: false, desc: 'Step names, in order (default: the operation name)'
      option :transaction, type: :flag, default: false, desc: 'Run the steps in a transaction block'
      option :parent, required: false, desc: 'Parent class (default: the slice or app NextStationOperation)'
      option :skip_tests, type: :flag, default: false, desc: 'Do not create a spec'
      option :force, type: :flag, default: false, desc: 'Overwrite existing files'

      describe_examples(
        'operations.users.create_user email:string age:integer --steps=find_account,create_user' =>
          'app/operations/users/create_user.rb',
        'operations.bans.ban_user user_id:integer --slice=admin --transaction' =>
          'slices/admin/operations/bans/ban_user.rb'
      )

      # rubocop:disable Metrics/ParameterLists -- the command's options
      def call(name:, params: [], slice: nil, steps: nil, transaction: false, parent: nil, skip_tests: false,
               force: false, **)
        # rubocop:enable Metrics/ParameterLists
        @root, namespace = target(slice)
        @key = name.split(%r{[./]}).map { |part| inflector.underscore(part) }
        @modules = [namespace, *@key[0...-1].map { |part| inflector.camelize(part) }]
        @params = Generators.parse_params(params)
        @steps = steps.nil? || steps.empty? ? [@key.last] : steps.map(&:to_s)
        Generators.check_steps!(@steps, named_after_operation: steps.nil? || steps.empty?)
        @transaction = transaction
        @parent = parent || slice_base_class(slice, namespace) || app_base_class || 'NextStation::Operation'

        write(fs.join(@root, *@key[0...-1], "#{@key.last}.rb"), operation_source, force)
        return if skip_tests

        write(spec_path(slice), spec_source, force)
        warn_without_rspec_helpers
      rescue Generators::Error => e
        raise Error, e.message
      end

      private

      attr_reader :params

      # Used by the templates.
      def class_name = [*@modules, inflector.camelize(@key.last)].join('::')
      def parent_class = @parent
      def step_names = @steps
      def transaction? = @transaction
      def sample_params = Generators.sample_params(params)

      # The spec uses NextStation's matchers; adding them to the helpers is the install command's job.
      def warn_without_rspec_helpers
        return if rspec_helpers_required?

        say 'Warning: spec/ does not require next_station/rspec, whose matchers the spec uses: ' \
            'run hanami next_station install'
      end

      def slice_base_class(slice, namespace)
        "#{namespace}::NextStationOperation" if slice && fs.exist?(fs.join(@root, BASE_FILE))
      end

      def operation_source
        "# frozen_string_literal: true\n\n#{Generators.nest(Generators.operation_class(binding), @modules)}"
      end

      def spec_source = Generators.render(SPEC_TEMPLATE, binding)

      def spec_path(slice)
        base = slice ? fs.join('spec', 'slices', inflector.underscore(slice)) : 'spec'
        fs.join(base, *@key[0...-1], "#{@key.last}_spec.rb")
      end

      def write(path, content, force)
        raise Error, "#{path} already exists (use --force to overwrite it)" if fs.exist?(path) && !force

        fs.write(path, content)
      end
    end

    if ::Hanami::CLI.within_hanami_app?
      ::Hanami::CLI.register 'next_station install', Install
      ::Hanami::CLI.register 'next_station operation', Operation
      AgentUpdate.new(Dir.pwd).call if AgentUpdate.run?
    end
  end
end
