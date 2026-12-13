require 'open3'

RSpec.describe SteamHydra::StartupManager do
  around do |example|
    saved_env = ENV.to_h.slice('Public', 'DiscordHook', 'SessionName', 'ServerMap', 'ServerPass', 'EnableMods')
    saved_config = SteamHydra.config.dup
    %w[Public DiscordHook SessionName ServerMap ServerPass EnableMods].each { |key| ENV.delete(key) }
    example.run
    %w[Public DiscordHook SessionName ServerMap ServerPass EnableMods].each { |key| ENV.delete(key) }
    saved_env.each { |key, value| ENV[key] = value }
    SteamHydra.config.replace(saved_config)
  end

  def load_config(env = {})
    env.each { |key, value| ENV[key] = value }
    SteamHydra.check_and_set_server('Valheim')
    SteamHydra.set_defaults
  end

  # Runs the assignments of the startup command through a real shell, to see what the startup script would get.
  def values_the_script_gets(*names)
    assignments = SteamHydra::StartupManager.build_startup_for_valheim.sub(%r{\./valheim\w*\.sh\z}, '')
    output, status = Open3.capture2('sh', '-c', "#{assignments} printenv #{names.join(' ')}")
    expect(status).to be_success
    return output.split("\n")
  end

  describe 'the Public setting' do
    it 'lists the server when it is not set' do
      load_config
      expect(SteamHydra.config[:public]).to eq(1)
    end

    { 'true' => 1, 'TRUE' => 1, '1' => 1, 'false' => 0, 'False' => 0, '0' => 0, '' => 0, 'flase' => 0 }.each do |value, expected|
      it "reads #{value.inspect} as #{expected}" do
        load_config('Public' => value)
        expect(SteamHydra.config[:public]).to eq(expected)
      end
    end

    it 'warns that an unlisted server cannot wait for players to leave' do
      allow(SteamHydra::LOG).to receive(:warn)

      load_config('Public' => 'false')

      expect(SteamHydra::LOG).to have_received(:warn).with(/cannot wait for players to leave/)
    end

    it 'does not warn on a listed server' do
      allow(SteamHydra::LOG).to receive(:warn)

      load_config('Public' => 'true')

      expect(SteamHydra::LOG).not_to have_received(:warn)
    end

    it 'reaches the game on an unlisted server' do
      load_config('Public' => 'false')
      expect(values_the_script_gets('FLAGARGS')).to eq(['-public 0'])
    end

    it 'reaches the game on a listed server' do
      load_config('Public' => 'true')
      expect(values_the_script_gets('FLAGARGS')).to eq(['-public 1'])
    end

    it 'goes in alongside crossplay' do
      load_config('Public' => 'false')
      SteamHydra.set_crossplay
      expect(values_the_script_gets('FLAGARGS')).to eq(['-public 0 -Crossplay 1'])
    end

    it 'is applied the same way with mods on and off' do
      load_config('Public' => 'false')
      vanilla = SteamHydra::StartupManager.build_startup_for_valheim
      load_config('Public' => 'false', 'EnableMods' => 'true')
      modded = SteamHydra::StartupManager.build_startup_for_valheim

      expect(vanilla).to include("FLAGARGS='-public 0'").and end_with('./valheim_start.sh')
      expect(modded).to include("FLAGARGS='-public 0'").and end_with('./valheim_modded_start.sh')
    end
  end

  describe 'values with shell characters' do
    it 'passes them to the script unchanged' do
      load_config('SessionName' => "Carl's Server", 'ServerMap' => "it's a world", 'ServerPass' => %q(pa'ss "w$rd` \ !))

      expect(values_the_script_gets('SERVERNAME', 'WORLDNAME', 'SAVEDIR', 'PASSWORD')).to eq(
        ["Carl's Server", "it's a world", "/server/saves/it's a world", %q(pa'ss "w$rd` \ !)]
      )
    end

    it 'passes plain values with spaces unchanged' do
      load_config('SessionName' => 'My Valheim Server', 'ServerMap' => 'myworld', 'ServerPass' => 'change-me')

      expect(values_the_script_gets('SERVERNAME', 'WORLDNAME', 'SAVEDIR', 'PASSWORD')).to eq(
        ['My Valheim Server', 'myworld', '/server/saves/myworld', 'change-me']
      )
    end

    it 'keeps an empty password as an empty value' do
      load_config('ServerPass' => '')

      expect(values_the_script_gets('PASSWORD', 'PORT')).to eq(['', '2456'])
    end
  end

  describe 'the DiscordHook setting' do
    before { SteamHydra.config.delete(:message_system) }

    it 'turns on notifications with a webhook' do
      load_config('DiscordHook' => 'https://discord.com/api/webhooks/1/abc')
      expect(SteamHydra.config[:message_system]).to eq(:discord)
    end

    it 'leaves notifications off when it is empty' do
      load_config('DiscordHook' => '')
      expect(SteamHydra.config).not_to have_key(:message_system)
    end

    it 'leaves notifications off when it is missing' do
      load_config
      expect(SteamHydra.config).not_to have_key(:message_system)
    end
  end
end
