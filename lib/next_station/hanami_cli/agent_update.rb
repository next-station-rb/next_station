# frozen_string_literal: true

require 'fileutils'
require_relative 'agent_files'
require_relative 'agent_manifest'

module NextStation
  module HanamiCLI
    # Brings the skill up to date after the gem changes. Bundler has no hook for that, so it runs
    # when the `hanami` CLI loads NextStation in an app. Only groups the app did not edit are written again, or
    # deleted when the gem no longer has them, as the sub agents of 1.1 to 1.3.
    # @api private
    class AgentUpdate
      # In development only: a deploy or a CI job must not change the app's files.
      # @param env [Hash{String => String}]
      # @param arguments [Array<String>] Of the command. One that names its environment is left alone.
      def self.run?(env: ENV, arguments: ARGV)
        return false unless [nil, '', 'false'].include?(env['CI'])
        return false if arguments.any? { |argument| argument.match?(/\A(--env\b|-e)/) }

        [nil, '', 'development'].include?(env['HANAMI_ENV'] || env['RACK_ENV'])
      end

      # @param root [String] The app's root.
      # @param err [IO] Reports go here, so the output of the command stays clean.
      def initialize(root, err: $stderr)
        @root = root
        @err = err
      end

      # Never raises for a file it cannot read or write: the command that is about to run matters more.
      def call
        return unless File.exist?(File.join(@root, AgentManifest::PATH))

        @manifest = AgentManifest.new(@root)
        return if !@manifest.auto_update? || @manifest.outdated.empty?

        @manifest.outdated.each { |group| update(group) }
        write(AgentManifest::PATH, @manifest.to_s)
      rescue SystemCallError, JSON::ParserError => e
        @err.puts "NextStation could not update its agent files: #{e.message.lines.first&.chomp}"
      end

      private

      def update(group)
        files = available[group]
        return retire(group) unless files

        case @manifest.status(group)
        when :intact then replace(group, files)
        when :edited then keep(group)
        else @manifest.forget(group)
        end
      end

      def retire(group)
        case @manifest.status(group)
        when :intact
          @manifest.files(group).each { |path| File.delete(File.join(@root, path)) }
          @err.puts "NextStation #{VERSION} no longer has #{group}, so it was deleted"
        when :edited
          @err.puts "NextStation #{VERSION} no longer has #{group}, but yours was edited, so it was kept: " \
                    'it is yours now'
        end
        @manifest.forget(group)
      end

      def replace(group, files)
        (@manifest.files(group) - files.keys).each { |path| File.delete(File.join(@root, path)) }
        files.each { |path, content| write(path, content) }
        @manifest.record(group, files)
        @err.puts "NextStation updated #{group} to #{VERSION}"
      end

      def keep(group)
        @manifest.acknowledge(group)
        @err.puts "NextStation #{VERSION} has a new #{group}, but yours was edited, so it was kept. To overwrite it: " \
                  'hanami next_station install --update-agents'
      end

      def available = @available ||= AgentFiles.groups(AgentFiles::TOOLS.keys)

      def write(path, content)
        file = File.join(@root, path)
        FileUtils.mkdir_p(File.dirname(file))
        File.write(file, content)
      end
    end
  end
end
