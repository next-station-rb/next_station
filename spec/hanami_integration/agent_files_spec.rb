# frozen_string_literal: true

require 'spec_helper'
require 'rubocop'
require 'yaml'
require 'next_station/hanami_cli/agent_files'

RSpec.describe NextStation::HanamiCLI::AgentFiles do
  let(:groups) { described_class.groups(names) }
  let(:names) { described_class::TOOLS.keys }
  let(:skill) { groups.fetch('.agents/skills/next-station') }
  let(:skill_file) { skill.fetch('.agents/skills/next-station/SKILL.md') }

  def front_matter(content) = YAML.safe_load(content[/\A---\n(.*?)^---\n/m, 1])

  it 'gives the shared directories only when no tool is named' do
    expect(described_class.groups([]).keys).to eq(%w[.agents/skills/next-station .agents/agents/next-station.md])
  end

  it 'gives each tool the sub agent in its directory, and Claude Code its own copy of the skill' do
    expect(groups.keys).to contain_exactly(
      '.agents/skills/next-station', '.claude/skills/next-station', '.agents/agents/next-station.md',
      '.opencode/agents/next-station.md', '.claude/agents/next-station.md', '.cursor/agents/next-station.md',
      '.gemini/agents/next-station.md', '.codex/agents/next-station.toml'
    )
    expect(groups.fetch('.claude/skills/next-station').values).to eq(skill.values)
  end

  it 'writes a skill that follows the Agent Skills specification, stamped with the version of the gem' do
    fields = front_matter(skill_file)

    expect(fields).to include('name' => 'next-station',
                              'metadata' => include('gem_version' => NextStation::VERSION))
    expect(fields['description'].size).to be <= 1024
    expect(fields['compatibility'].size).to be <= 500
  end

  it 'links only to files of the skill, and to every one of them' do
    links = skill_file.scan(/\]\(([^)#]+)\)/).flatten.uniq
    references = skill.keys.map { |path| path.delete_prefix('.agents/skills/next-station/') } - ['SKILL.md']

    expect(links).to match_array(references)
  end

  it 'links only to sections that exist' do
    files = described_class.groups([]).values.reduce(:merge)
    headings = files.transform_values do |text|
      text.scan(/^#+ (.+)$/).flatten.map { |title| title.downcase.gsub(/[^a-z0-9_ -]/, '').tr(' ', '-') }
    end
    broken = files.flat_map do |path, text|
      text.scan(/\]\(([^)#\s:]*)#([^)]+)\)/).filter_map do |file, anchor|
        target = file.empty? ? path : File.expand_path(file, "/#{File.dirname(path)}").delete_prefix('/')
        "#{path}: #{file}##{anchor}" unless headings.fetch(target, []).include?(anchor)
      end
    end

    expect(broken).to be_empty
  end

  it 'has Ruby examples that parse' do
    examples = skill.flat_map do |path, content|
      content.scan(/^```ruby\n(.*?)^```/m).flatten.map { |code| [path, code] }
    end

    expect(examples).not_to be_empty
    examples.each do |path, code|
      expect(RuboCop::ProcessedSource.new(code, 3.3)).to be_valid_syntax, "#{path}:\n#{code}"
    end
  end

  it 'marks the OpenCode one as a sub agent, a field the other tools do not have' do
    sub_agent = ->(path) { front_matter(groups.fetch(path).fetch(path)) }

    expect(sub_agent['.opencode/agents/next-station.md']).to include('name' => 'next-station', 'mode' => 'subagent')
    expect(sub_agent['.gemini/agents/next-station.md'].keys).to eq(%w[name description])
  end

  it 'writes the Codex one as TOML, with the instructions in a literal string' do
    path = '.codex/agents/next-station.toml'

    expect(described_class.instructions).not_to include("'''")
    expect(described_class::DESCRIPTION).not_to match(/["\\]/)
    expect(groups.fetch(path).fetch(path))
      .to include(%(name = "next-station"\n), "developer_instructions = '''\n#{described_class.instructions}'''\n")
  end
end
