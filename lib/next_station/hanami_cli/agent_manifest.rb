# frozen_string_literal: true

require 'digest'
require 'json'
require_relative '../version'

module NextStation
  module HanamiCLI
    # What the gem wrote for coding agents, in `.agents/next-station.json`: for each group of {AgentFiles}, the version
    # that wrote it and a checksum per file, which tells the app's edits apart from the gem's own text. It is committed
    # with the app, so it also holds the switch of {AgentUpdate} (`auto_update`).
    # @api private
    class AgentManifest
      PATH = '.agents/next-station.json'

      # @param root [String] The app's root.
      # @raise [JSON::ParserError]
      def initialize(root)
        @root = root
        file = File.join(root, PATH)
        @saved = File.read(file) if File.exist?(file)
        @data = { 'auto_update' => true, 'groups' => {} }.merge(@saved ? JSON.parse(@saved) : {})
      end

      def auto_update? = @data['auto_update'] != false
      def any? = groups.any?
      def changed? = to_s != @saved
      def to_s = "#{JSON.pretty_generate(@data)}\n"

      # @param group [String] A key of {AgentFiles.groups}.
      # @param files [Hash{String => String}] Its files, as they are on disk now.
      def record(group, files)
        groups[group] = { 'gem_version' => VERSION, 'files' => files.transform_values { |text| checksum(text) } }
      end

      # @return [Array<String>] The groups an older version of the gem wrote. A newer one is left alone, so an older
      #   checkout never takes the files back.
      def outdated
        groups.select { |_, entry| Gem::Version.new(entry['gem_version']) < Gem::Version.new(VERSION) }.keys
      end

      # @return [Array<String>] The files the gem wrote in the group.
      def files(group) = groups.fetch(group)['files'].keys

      # @return [Symbol] `:intact`, `:edited`, or `:removed` when the app deleted all its files.
      def status(group)
        entry = groups.fetch(group)
        return :removed if files(group).none? { |path| File.exist?(File.join(@root, path)) }

        entry['files'].all? { |path, sum| current_checksum(path) == sum } ? :intact : :edited
      end

      # Keeps the checksums, so the group still counts as edited later, but does not report it again for this version.
      def acknowledge(group) = groups.fetch(group)['gem_version'] = VERSION

      def forget(group) = groups.delete(group)

      private

      def groups = @data['groups']

      def current_checksum(path)
        file = File.join(@root, path)
        checksum(File.read(file)) if File.exist?(file)
      end

      # Line endings do not count: git may convert them on checkout.
      def checksum(text) = Digest::SHA256.hexdigest(text.b.gsub("\r\n", "\n"))
    end
  end
end
