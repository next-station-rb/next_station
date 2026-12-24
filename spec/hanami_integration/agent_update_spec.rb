# frozen_string_literal: true

require 'spec_helper'
require 'stringio'
require 'tmpdir'
require 'next_station/hanami_cli/agent_update'

RSpec.describe NextStation::HanamiCLI::AgentUpdate do
  let(:root) { Dir.mktmpdir }
  let(:err) { StringIO.new }
  let(:skill) { '.agents/skills/next-station' }
  let(:skill_file) { "#{skill}/SKILL.md" }
  let(:copy) { '.claude/skills/next-station' }
  let(:copy_file) { "#{copy}/SKILL.md" }
  let(:sub_agent) { '.agents/agents/next-station.md' }
  let(:manifest_file) { NextStation::HanamiCLI::AgentManifest::PATH }
  let(:manifest) { JSON.parse(read(manifest_file)) }
  let(:current) { NextStation::HanamiCLI::AgentFiles.groups(['claude']) }

  # What an older gem left: other texts, and a reference that no longer exists.
  before do
    install('0.9.0', skill => { skill_file => "old\n", "#{skill}/references/gone.md" => "gone\n" },
                     copy => { copy_file => "old\n" })
  end

  after { FileUtils.remove_entry(root) }

  def read(path) = File.read(File.join(root, path))
  def exist?(path) = File.exist?(File.join(root, path))

  def write(path, content)
    FileUtils.mkdir_p(File.dirname(File.join(root, path)))
    File.binwrite(File.join(root, path), content)
  end

  def install(version, groups)
    groups.each_value { |files| files.each { |path, content| write(path, content) } }
    stub_const('NextStation::VERSION', version)
    manifest = NextStation::HanamiCLI::AgentManifest.new(root)
    groups.each { |group, files| manifest.record(group, files) }
    write(manifest_file, manifest.to_s)
    stub_const('NextStation::VERSION', '1.2.0')
  end

  def update = described_class.new(root, err: err).call

  it 'writes the files again after the gem changes, once' do
    update

    expect(read(skill_file)).to eq(current[skill][skill_file]).and include('1.2.0')
    expect(exist?("#{skill}/references/testing.md")).to be(true)
    expect(exist?("#{skill}/references/gone.md")).to be(false)
    expect(read(copy_file)).to eq(current[copy][copy_file])
    expect(err.string).to eq("NextStation updated #{skill} to 1.2.0\nNextStation updated #{copy} to 1.2.0\n")

    expect { update }.not_to(change { [err.string, read(manifest_file)] })
  end

  it 'keeps a group the app edited, says so once, and updates the others' do
    write(skill_file, "mine\n")
    2.times { update }

    expect(read(skill_file)).to eq("mine\n")
    expect(exist?("#{skill}/references/gone.md")).to be(true)
    expect(read(copy_file)).to eq(current[copy][copy_file])
    expect(err.string.scan('--update-agents').size).to eq(1)
  end

  it 'still keeps an edited group in later versions' do
    write(skill_file, "mine\n")
    update
    stub_const('NextStation::VERSION', '1.3.0')
    update

    expect(read(skill_file)).to eq("mine\n")
    expect(err.string.scan('--update-agents').size).to eq(2)
  end

  it 'does not take converted line endings for an edit' do
    write(skill_file, "old\r\n")
    update

    expect(read(skill_file)).to eq(current[skill][skill_file])
  end

  it 'does not bring back what the app deleted' do
    FileUtils.rm_rf(File.join(root, skill))
    update

    expect(exist?(skill)).to be(false)
    expect(manifest['groups'].keys).to eq([copy])
  end

  context 'with the sub agent of an older version' do
    before { install('0.9.0', skill => { skill_file => "old\n" }, sub_agent => { sub_agent => "old\n" }) }

    it 'deletes it, once' do
      2.times { update }

      expect(exist?(sub_agent)).to be(false)
      expect(manifest['groups'].keys).not_to include(sub_agent)
      expect(err.string.scan("no longer has #{sub_agent}, so it was deleted").size).to eq(1)
    end

    it 'keeps it when the app edited it, and says so once' do
      write(sub_agent, "mine\n")
      2.times { update }

      expect(read(sub_agent)).to eq("mine\n")
      expect(manifest['groups'].keys).not_to include(sub_agent)
      expect(err.string.scan('it is yours now').size).to eq(1)
    end

    it 'says nothing when the app had deleted it' do
      File.delete(File.join(root, sub_agent))
      update

      expect(err.string).not_to include(sub_agent)
      expect(manifest['groups'].keys).not_to include(sub_agent)
    end
  end

  it 'changes nothing with an older gem, with auto_update off, or without a manifest' do
    stub_const('NextStation::VERSION', '0.8.0')
    update
    stub_const('NextStation::VERSION', '1.2.0')
    write(manifest_file, JSON.generate(manifest.merge('auto_update' => false)))
    update
    File.delete(File.join(root, manifest_file))
    update

    expect(read(skill_file)).to eq("old\n")
    expect(exist?(manifest_file)).to be(false)
    expect(err.string).to be_empty
  end

  it 'reports a manifest it cannot read, without raising' do
    write(manifest_file, '<<<<<<< HEAD')

    expect { update }.not_to raise_error
    expect(err.string).to include('could not update its agent files')
    expect(read(skill_file)).to eq("old\n")
  end

  it 'runs in development only' do
    run = ->(env, *arguments) { described_class.run?(env: env, arguments: arguments) }

    expect([run[{}], run[{ 'HANAMI_ENV' => 'development' }, 'dev'], run[{ 'CI' => 'false' }]]).to all(be(true))
    expect([run[{ 'CI' => 'true' }], run[{ 'HANAMI_ENV' => 'production' }], run[{ 'RACK_ENV' => 'test' }],
            run[{}, 'db', 'migrate', '--env=production'], run[{}, 'db', 'migrate', '-e', 'test']]).to all(be(false))
  end
end
