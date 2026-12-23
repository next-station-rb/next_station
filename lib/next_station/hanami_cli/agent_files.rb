# frozen_string_literal: true

require_relative '../generators'
require_relative '../version'

module NextStation
  module HanamiCLI
    # What `hanami next_station install` writes for coding agents: a skill that teaches NextStation, and a sub agent
    # that follows it. It only builds the contents, the command writes them.
    #
    # Skills have a shared directory, `.agents/skills`, which OpenCode, Codex, Cursor, Gemini CLI and Copilot read.
    # Claude Code reads its own only, so it gets a copy. Sub agents have no shared one yet: the generic definition
    # goes in `.agents/agents`, and each tool the app uses gets it in its own directory and format.
    # @api private
    module AgentFiles
      NAME = 'next-station'
      DESCRIPTION = 'Builds, changes, tests and reviews NextStation operations in this Hanami app. Use it for ' \
                    'business operations, their contracts, errors and specs, and the actions that call them.'

      # A coding agent with a directory of its own.
      # `markers` are the paths that show the app uses it, `skill` its skills directory when it ignores `.agents`,
      # and `format` one of the methods below.
      Tool = Struct.new(:markers, :sub_agent, :format, :skill)

      TOOLS = {
        'opencode' => Tool.new(%w[.opencode opencode.json opencode.jsonc], ".opencode/agents/#{NAME}.md", :opencode),
        'claude' => Tool.new(%w[.claude CLAUDE.md], ".claude/agents/#{NAME}.md", :markdown, '.claude/skills'),
        'cursor' => Tool.new(%w[.cursor], ".cursor/agents/#{NAME}.md", :markdown),
        'gemini' => Tool.new(%w[.gemini GEMINI.md], ".gemini/agents/#{NAME}.md", :markdown),
        'codex' => Tool.new(%w[.codex], ".codex/agents/#{NAME}.toml", :toml)
      }.freeze

      SKILLS_DIR = '.agents/skills'
      SUB_AGENT = ".agents/agents/#{NAME}.md".freeze
      TEMPLATES = File.expand_path('agent_files', __dir__)

      module_function

      # @param names [Array<String>] Keys of {TOOLS}.
      # @return [Hash{String => Hash{String => String}}] The skill directories and the sub agent files to install,
      #   each with its files (path => content), so each one is written or skipped as a whole.
      def groups(names)
        tools = TOOLS.values_at(*names)
        skills = [SKILLS_DIR, *tools.filter_map(&:skill)].to_h { |dir| ["#{dir}/#{NAME}", skill("#{dir}/#{NAME}")] }
        sub_agents = { SUB_AGENT => markdown }.merge(tools.to_h { |tool| [tool.sub_agent, send(tool.format)] })
        skills.merge(sub_agents.to_h { |path, content| [path, { path => content }] })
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

      def markdown(extra = '')
        "---\nname: #{NAME}\ndescription: #{DESCRIPTION}\n#{extra}---\n\n#{instructions}"
      end

      # Without a mode, OpenCode takes it for a primary agent.
      def opencode = markdown("mode: subagent\n")

      # A literal string (''') keeps the Markdown as it is.
      def toml
        "name = \"#{NAME}\"\ndescription = \"#{DESCRIPTION}\"\ndeveloper_instructions = '''\n#{instructions}'''\n"
      end

      def instructions = File.read(File.join(TEMPLATES, 'sub_agent.md'))
    end
  end
end
