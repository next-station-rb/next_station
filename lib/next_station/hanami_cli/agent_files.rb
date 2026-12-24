# frozen_string_literal: true

require_relative '../generators'
require_relative '../version'

module NextStation
  module HanamiCLI
    # What `hanami next_station install` writes for coding agents: a skill that teaches NextStation. It only builds the
    # contents, the command writes them.
    #
    # Skills have a shared directory, `.agents/skills`, which OpenCode, Codex, Cursor, Gemini CLI and Copilot read.
    # Claude Code reads its own only, so it gets a copy.
    # @api private
    module AgentFiles
      NAME = 'next-station'
      SKILLS_DIR = '.agents/skills'
      TEMPLATES = File.expand_path('agent_files', __dir__)

      # A coding agent. `markers` are the paths that show the app uses it, and `skills_dir` its skills directory when it
      # ignores the shared one.
      Tool = Struct.new(:markers, :skills_dir)

      TOOLS = {
        'opencode' => Tool.new([]),
        'claude' => Tool.new(%w[.claude CLAUDE.md], '.claude/skills'),
        'cursor' => Tool.new([]),
        'gemini' => Tool.new([]),
        'codex' => Tool.new([])
      }.freeze

      module_function

      # @param names [Array<String>] Keys of {TOOLS}.
      # @return [Hash{String => Hash{String => String}}] The directories of the skill to install, each with its files
      #   (path => content), so each one is written or skipped as a whole.
      def groups(names)
        [SKILLS_DIR, *TOOLS.values_at(*names).filter_map(&:skills_dir)].to_h do |dir|
          ["#{dir}/#{NAME}", skill("#{dir}/#{NAME}")]
        end
      end

      # @param dir [String]
      # @return [Hash{String => String}] The files of the skill, under `dir`.
      def skill(dir)
        root = File.join(TEMPLATES, 'skill')
        Dir.glob('**/*.{md,erb}', base: root).sort.to_h do |file|
          path = File.join(root, file)
          content = file.end_with?('.erb') ? Generators.render(path, binding) : File.read(path)
          ["#{dir}/#{file.delete_suffix('.erb')}", content]
        end
      end
    end
  end
end
