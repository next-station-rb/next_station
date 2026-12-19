# frozen_string_literal: true

require 'erb'

module NextStation
  # What the Rails and the Hanami generators share, with no framework in it: parsing `param:type` arguments,
  # checking step names, the operation class template, and enabling the cops in `.rubocop.yml`.
  # @api private
  module Generators
    # A bad argument; each generator shows it in its own way.
    class Error < ArgumentError; end

    # A param of the generated contract: its name, its dry-schema type and a valid sample for the spec.
    Param = Struct.new(:name, :dry_type, :sample)

    # Generator types, as in `rails generate model`, to their dry-schema type and a sample value.
    TYPES = {
      'string' => [:string, "'text'"],
      'text' => [:string, "'text'"],
      'integer' => [:integer, '1'],
      'float' => [:float, '1.5'],
      'decimal' => [:decimal, "'9.99'"],
      'boolean' => [:bool, 'true'],
      'date' => [:date, "'2026-01-01'"],
      'datetime' => [:date_time, "'2026-01-01T10:00:00Z'"],
      'time' => [:time, "'2026-01-01T10:00:00Z'"],
      'array' => [:array, "['value']"],
      'hash' => [:hash, "{ key: 'value' }"]
    }.freeze
    IDENTIFIER = /\A[a-z_][a-z0-9_]*\z/

    # The class definition of a generated operation (see {.operation_class}).
    OPERATION_CLASS_TEMPLATE = File.expand_path('generators/operation_class.rb.erb', __dir__)

    # The entry added under `plugins:` in .rubocop.yml.
    RUBOCOP_PLUGIN = "  - next_station:\n      require_path: rubocop/next_station\n"

    module_function

    # @param specs [Array<String>] `name` or `name:type`; the type defaults to string.
    # @return [Array<Param>]
    # @raise [Error]
    def parse_params(specs)
      specs.map do |spec|
        name, type = spec.split(':', 2)
        type ||= 'string'
        raise Error, "Invalid param name: #{name}" unless name.match?(IDENTIFIER)

        dry_type, sample = TYPES.fetch(type.downcase) do
          raise Error, "Unknown type #{type} for #{name}. Use one of: #{TYPES.keys.join(', ')}"
        end
        Param.new(name, dry_type, sample)
      end
    end

    # @param steps [Array<String>]
    # @param named_after_operation [Boolean] Whether the only step took the operation's name (no step was given).
    # @raise [Error] For a step name that is not an identifier or that clashes with NextStation::Operation.
    def check_steps!(steps, named_after_operation:)
      invalid = steps.grep_v(IDENTIFIER)
      raise Error, "Invalid step names: #{invalid.join(', ')}" unless invalid.empty?

      clashing = steps.select { |step| reserved?(step) }
      return if clashing.empty?

      hint = if named_after_operation
               'The step is named after the operation: name it with --steps.'
             else
               'Pick other names.'
             end
      raise Error, "Step names clash with methods of NextStation::Operation: #{clashing.join(', ')}. #{hint}"
    end

    def reserved?(name)
      NextStation::Operation.method_defined?(name) || NextStation::Operation.private_method_defined?(name)
    end

    # `{ email: 'text', age: 1 }`, valid for the generated contract.
    # @param params [Array<Param>]
    def sample_params(params)
      return '{}' if params.empty?

      "{ #{params.map { |param| "#{param.name}: #{param.sample}" }.join(', ')} }"
    end

    # The operation class, in the order the NextStation/OperationLayout cop expects.
    # @param context [Binding] Gives `class_name`, `parent_class`, `params`, `step_names` and `transaction?`.
    # @return [String]
    def operation_class(context)
      render(OPERATION_CLASS_TEMPLATE, context)
    end

    # @param path [String] An ERB template.
    # @param context [Binding]
    def render(path, context)
      ERB.new(File.read(path), trim_mode: '-').result(context)
    end

    # A definition nested in a module per namespace (`Users::CreateUser` in `module Users`), as RuboCop's
    # Style/ClassAndModuleChildren expects.
    # @param definition [String]
    # @param modules [Array<String>] Module names, outermost first.
    def nest(definition, modules)
      indented = definition.gsub(/^(?=.)/, '  ' * modules.size)
      opening = modules.each_with_index.map { |name, depth| "#{'  ' * depth}module #{name}\n" }.join
      closing = modules.each_index.to_a.reverse.map { |depth| "#{'  ' * depth}end\n" }.join
      "#{opening}#{indented}#{closing}"
    end

    # Enables the NextStation cops in the content of a .rubocop.yml.
    # @param content [String]
    # @return [Array(Symbol, String)] `[:added, new_content]`, `[:present, content]` when they already are, or
    #   `[:inline, content]` for an inline `plugins: [a, b]` list, which cannot take a nested entry.
    def enable_cops(content)
      return [:present, content] if content.include?('rubocop/next_station')
      return [:added, content.sub(/^plugins:[ \t]*\n/) { |line| "#{line}#{RUBOCOP_PLUGIN}" }] \
        if content.match?(/^plugins:[ \t]*$/)
      return [:inline, content] if content.match?(/^plugins:/)

      separator = content.empty? || content.end_with?("\n") ? '' : "\n"
      [:added, "#{content}#{separator}#{"\n" unless content.empty?}plugins:\n#{RUBOCOP_PLUGIN}"]
    end

    # The line that loads NextStation's matchers and helpers in a spec helper.
    RSPEC_REQUIRE = "require 'next_station/rspec'\n"

    # @param content [String]
    # @return [Boolean] Whether the content already requires the RSpec helpers.
    def rspec_helpers_required?(content)
      content.match?(%r{^\s*require ["']next_station/rspec["']})
    end

    # Requires NextStation's RSpec helpers in the content of a spec helper: after the line `after` matches, else
    # after its last top-level require, else after its magic comments.
    # @param content [String]
    # @param after [Regexp]
    # @return [Array(Symbol, String)] `[:added, new_content]`, or `[:present, content]` when it already does.
    def require_rspec_helpers(content, after:)
      return [:present, content] if rspec_helpers_required?(content)

      anchor = content.match(after) || content.to_enum(:scan, /^require\b.*\n/).map { Regexp.last_match }.last
      position = anchor ? anchor.end(0) : content.match(/\A(?:#.*\n)*\n?/).end(0)
      [:added, content.dup.insert(position, RSPEC_REQUIRE)]
    end

    # The hint shown when {.enable_cops} cannot edit an inline list.
    INLINE_PLUGINS_HINT = 'add `- next_station: { require_path: rubocop/next_station }` to the plugins of ' \
                          '.rubocop.yml by hand'
  end
end
