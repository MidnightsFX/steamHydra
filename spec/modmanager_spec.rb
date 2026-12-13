require 'tmpdir'

RSpec.describe SteamHydra do
  describe 'thunderstore_manager' do
    WebMock.allow_net_connect!

    it 'can request packages for a community' do
      SteamHydra.set_debug
      modlist = SteamHydra::ThunderstoreAPI.get_available_modlist(SteamHydra::MOD_SITES['thunderstore'])
      # File.open("test.json", "w") do |file|
      #   modlist.each do |mod_entry|
      #     file.write("#{mod_entry}\n")
      #   end
      # end

    end

    it 'queries the local mod_db' do
      mod_result = SteamHydra::ModLibrary.check_for_named_mod("ValheimArmory")
      puts "Mod: #{mod_result}"
    end

    it 'updates the local moddb', :update_moddb do
      SteamHydra.set_debug
      # Built from scratch, so the bundled mod db does not carry delisted mods or the tables of older versions.
      FileUtils.rm_f("#{SteamHydra::FileManipulator.gem_resource_location}/steamhydra/cache/mod_library.db")
      SteamHydra::ModLibrary.set_internal_moddb
      SteamHydra::ModLibrary.populate_game_mod_library(:valheim, true, false)
    end

    it 'checks the local modprofile cache' do 
      puts SteamHydra::ModManager.check_mod_profile
    end

    it 'downloads and installs modfiles that are managed, removes unmanaged ones', :modtest do
      SteamHydra.set_debug
      ENV['Mods'] = "ValheimFortress,ValheimArmory,EpicLoot+0.9.20,LVH-IT-UseEquipmentInWater,Smoothbrain-CreatureLevelAndLootControl+4.5.11"
      SteamHydra.check_and_set_server("Valheim")
      SteamHydra.set_cfg_value(:modded, true)
      SteamHydra::ModManager.install_or_update_mods(server_directory: "#{__dir__}/test_data/")
    end

    it 'should check the modprofile and moddb for updates', :modupdate do
      puts SteamHydra::ModManager.updates_available_from_mod_profile("#{__dir__}/test_data/mod_profile.json")
    end
  end

  describe 'valheim_install_update_remove_mod' do
    let(:server_directory) { "#{Dir.mktmpdir}/" }
    let(:requested_mod) do
      { name: 'ModWithDeps', owner: 'SomeAuthor', full_name: 'SomeAuthor-ModWithDeps', target_version: '1.0.0',
        version_download_url: 'https://thunderstore.io/package/download/SomeAuthor/ModWithDeps/1.0.0/',
        dependencies: 'denikson-BepInExPack_Valheim-5.4.2202,SomeAuthor-RemovedDep-2.0.0,SomeAuthor-AvailableDep-3.0.0' }
    end
    let(:available_dep) do
      { name: 'AvailableDep', owner: 'SomeAuthor', full_name: 'SomeAuthor-AvailableDep', target_version: '3.0.0',
        version_download_url: 'https://thunderstore.io/package/download/SomeAuthor/AvailableDep/3.0.0/', dependencies: '' }
    end

    before do
      # A mod that is no longer requested, it should still be removed when a dependency lookup fails.
      File.write("#{server_directory}mod_profile.json", JSON.generate({ installed: [{ name: 'UnmanagedMod', version: '1.0.0', full_name: 'SomeAuthor-UnmanagedMod' }] }))
      allow(SteamHydra::FileManipulator).to receive(:ensure_file)
      allow(SteamHydra::ModManager).to receive(:install_mod).and_return(true)
      allow(SteamHydra::Notifications).to receive(:SendMessage)
      allow(SteamHydra::LOG).to receive(:warn)
      allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod).with('SomeAuthor-ModWithDeps').and_return(requested_mod)
      allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod_by_author).with('RemovedDep', 'SomeAuthor').and_return(nil)
      allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod_by_author).with('AvailableDep', 'SomeAuthor').and_return(available_dep)
      allow(SteamHydra::ModLibrary).to receive(:unread_sources).and_return([])
    end

    after do
      FileUtils.rm_rf(server_directory)
    end

    def run_mod_pass(server_directory)
      SteamHydra::ModManager.valheim_install_update_remove_mod([requested_mod], true, staging_directory: "#{server_directory}modtemp", server_directory: server_directory)
    end

    def installed_mod_names(server_directory)
      JSON.parse(File.read("#{server_directory}mod_profile.json"), symbolize_names: true)[:installed].map { |mod| mod[:name] }
    end

    it 'skips a dependency that is missing from the mod db and carries on with the rest of the pass' do
      expect { run_mod_pass(server_directory) }.not_to raise_error

      expect(SteamHydra::LOG).to have_received(:warn).with(/SomeAuthor-ModWithDeps requires SomeAuthor-RemovedDep-2.0.0/)
      expect(SteamHydra::ModManager).to have_received(:install_mod).with(available_dep, anything, server_directory)
      expect(SteamHydra::ModManager).to have_received(:install_mod).with(requested_mod, anything, server_directory)
      expect(SteamHydra::ModManager).not_to have_received(:install_mod).with(nil, anything, anything)
      expect(installed_mod_names(server_directory)).to contain_exactly('ModWithDeps', 'AvailableDep')
    end

    it 'installs the requested mod when its own metadata is missing from the mod db' do
      allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod).with('SomeAuthor-ModWithDeps').and_return(nil)

      expect { run_mod_pass(server_directory) }.not_to raise_error

      expect(SteamHydra::LOG).to have_received(:warn).with(/Could not find SomeAuthor-ModWithDeps in the mod db/)
      expect(SteamHydra::ModManager).to have_received(:install_mod).with(requested_mod, anything, server_directory)
      expect(installed_mod_names(server_directory)).to contain_exactly('ModWithDeps')
    end

    it 'looks up a dependency from a team whose name contains a hyphen by its full team name' do
      hyphenated_team_dep = { name: 'UseEquipmentInWater', owner: 'LVH-IT', full_name: 'LVH-IT-UseEquipmentInWater', target_version: '0.2.4',
                              version_download_url: 'https://thunderstore.io/package/download/LVH-IT/UseEquipmentInWater/0.2.4/', dependencies: '' }
      allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod).with('SomeAuthor-ModWithDeps')
        .and_return(requested_mod.merge(dependencies: 'denikson-BepInExPack_Valheim-5.4.2202,LVH-IT-UseEquipmentInWater-0.2.4'))
      allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod_by_author).with('UseEquipmentInWater', 'LVH-IT').and_return(hyphenated_team_dep)

      expect { run_mod_pass(server_directory) }.not_to raise_error

      expect(SteamHydra::ModLibrary).to have_received(:check_for_named_mod_by_author).with('UseEquipmentInWater', 'LVH-IT')
      expect(SteamHydra::ModLibrary).not_to have_received(:check_for_named_mod_by_author).with('BepInExPack_Valheim', anything)
      expect(SteamHydra::LOG).not_to have_received(:warn)
      expect(SteamHydra::ModManager).to have_received(:install_mod).with(hyphenated_team_dep, anything, server_directory)
      expect(installed_mod_names(server_directory)).to contain_exactly('ModWithDeps', 'UseEquipmentInWater')
    end

    it 'looks up a dependency on a prerelease version, which Hexium has' do
      allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod).with('SomeAuthor-ModWithDeps')
        .and_return(requested_mod.merge(dependencies: 'LVH-IT-AvailableDep-3.0.0-beta.2'))
      allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod_by_author).with('AvailableDep', 'LVH-IT').and_return(available_dep)

      run_mod_pass(server_directory)

      expect(installed_mod_names(server_directory)).to contain_exactly('ModWithDeps', 'AvailableDep')
    end

    it 'does not remove mods while the mod list of a source was never read' do
      allow(SteamHydra::ModLibrary).to receive(:unread_sources).and_return([{ id: 'https://mods.example.com' }])

      run_mod_pass(server_directory)

      expect(SteamHydra::LOG).to have_received(:warn).with(/Not removing \["UnmanagedMod"\] until the mod list of https:\/\/mods.example.com can be read/)
      expect(installed_mod_names(server_directory)).to contain_exactly('ModWithDeps', 'AvailableDep', 'UnmanagedMod')
    end

    describe 'with a dependency that is also requested at a pinned version' do
      let(:pinned_dep) { available_dep.merge(target_version: '2.0.0', version_download_url: 'https://thunderstore.io/package/download/SomeAuthor/AvailableDep/2.0.0/') }

      before do
        allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod).with(/\Asomeauthor-AvailableDep\z/i).and_return(available_dep)
      end

      def run_pinned_pass(server_directory)
        SteamHydra::ModManager.valheim_install_update_remove_mod([requested_mod, pinned_dep], true, staging_directory: "#{server_directory}modtemp", server_directory: server_directory)
      end

      def installed_dep_version(server_directory)
        JSON.parse(File.read("#{server_directory}mod_profile.json"), symbolize_names: true)[:installed].find { |mod| mod[:name] == 'AvailableDep' }[:version]
      end

      it 'installs the pinned version and not the latest' do
        run_pinned_pass(server_directory)

        expect(SteamHydra::ModManager).to have_received(:install_mod).with(pinned_dep, anything, server_directory)
        expect(SteamHydra::ModManager).not_to have_received(:install_mod).with(available_dep, anything, anything)
        expect(installed_dep_version(server_directory)).to eq('2.0.0')
      end

      it 'recognises the pinned mod when its source writes the author in another case' do
        pinned_dep[:full_name] = 'someauthor-AvailableDep'

        run_pinned_pass(server_directory)

        expect(SteamHydra::ModManager).not_to have_received(:install_mod).with(available_dep, anything, anything)
        expect(installed_dep_version(server_directory)).to eq('2.0.0')
      end

      it 'keeps the pinned version on the next start without reinstalling it' do
        run_pinned_pass(server_directory)
        run_pinned_pass(server_directory)

        expect(SteamHydra::ModManager).to have_received(:install_mod).with(pinned_dep, anything, server_directory).once
        expect(installed_dep_version(server_directory)).to eq('2.0.0')
      end

      it 'moves a dependency already installed at the latest down to the pin' do
        File.write("#{server_directory}mod_profile.json", JSON.generate({ installed: [{ name: 'AvailableDep', version: '3.0.0', full_name: 'SomeAuthor-AvailableDep' }] }))

        run_pinned_pass(server_directory)

        expect(SteamHydra::ModManager).to have_received(:install_mod).with(pinned_dep, anything, server_directory).once
        expect(installed_dep_version(server_directory)).to eq('2.0.0')
      end
    end
  end

  describe 'requested_mod_list' do
    around do |example|
      original_mods = ENV['Mods']
      example.run
      ENV['Mods'] = original_mods
    end

    it 'splits names and pinned versions' do
      ENV['Mods'] = 'SomeAuthor-First,SomeAuthor-Second+1.2.3'

      expect(SteamHydra::ModManager.requested_mod_list).to eq([['SomeAuthor-First'], ['SomeAuthor-Second', '1.2.3']])
    end

    it 'ignores spaces and line breaks around the commas' do
      ENV['Mods'] = " SomeAuthor-First , SomeAuthor-Second+1.2.3,\n  SomeAuthor-Third\n"

      expect(SteamHydra::ModManager.requested_mod_list).to eq([['SomeAuthor-First'], ['SomeAuthor-Second', '1.2.3'], ['SomeAuthor-Third']])
    end

    it 'ignores empty entries, which would otherwise match every mod' do
      ENV['Mods'] = 'SomeAuthor-First,, ,'

      expect(SteamHydra::ModManager.requested_mod_list).to eq([['SomeAuthor-First']])
    end

    it 'is empty for an empty or missing list' do
      ENV['Mods'] = ''
      expect(SteamHydra::ModManager.requested_mod_list).to eq([])

      ENV.delete('Mods')
      expect(SteamHydra::ModManager.requested_mod_list).to eq([])
    end
  end

  describe 'install_or_update_mods' do
    around do |example|
      original_mods = ENV['Mods']
      original_modded = SteamHydra.config[:modded]
      example.run
      ENV['Mods'] = original_mods
      SteamHydra.set_cfg_value(:modded, original_modded)
    end

    before do
      SteamHydra.check_and_set_server('Valheim')
      allow(SteamHydra::LOG).to receive(:warn)
      allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod)
      allow(SteamHydra::ModManager).to receive(:valheim_install_update_remove_mod)
    end

    it 'warns and leaves the mods alone when mods are listed but not enabled' do
      SteamHydra.set_cfg_value(:modded, false)
      ENV['Mods'] = 'SomeAuthor-SomeMod'

      expect { SteamHydra::ModManager.install_or_update_mods(server_directory: '/nowhere/') }.not_to raise_error

      expect(SteamHydra::LOG).to have_received(:warn).with(/EnableMods is not 'true'/)
      expect(SteamHydra::ModLibrary).not_to have_received(:check_for_named_mod)
      expect(SteamHydra::ModManager).not_to have_received(:valheim_install_update_remove_mod)
    end

    it 'says nothing on a server without mods' do
      SteamHydra.set_cfg_value(:modded, false)
      ENV.delete('Mods')

      SteamHydra::ModManager.install_or_update_mods(server_directory: '/nowhere/')

      expect(SteamHydra::LOG).not_to have_received(:warn)
    end

    it 'resolves every entry of the list when mods are enabled' do
      SteamHydra.set_cfg_value(:modded, true)
      ENV['Mods'] = 'SomeAuthor-First, SomeAuthor-Second+1.2.3'
      first = { name: 'First', full_name: 'SomeAuthor-First', target_version: '9.0.0' }
      second = { name: 'Second', full_name: 'SomeAuthor-Second', target_version: '1.2.3' }
      allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod).with('SomeAuthor-First').and_return(first)
      allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod).with('SomeAuthor-Second', version: '1.2.3').and_return(second)

      SteamHydra::ModManager.install_or_update_mods(server_directory: '/nowhere/')

      expect(SteamHydra::ModManager).to have_received(:valheim_install_update_remove_mod).with([first, second], true, server_directory: '/nowhere/')
    end
  end

  describe 'updates_available_from_mod_profile' do
    let(:modprofile_directory) { "#{Dir.mktmpdir}/" }

    before do
      # The missing mod is listed first so the check has to carry on past it.
      File.write("#{modprofile_directory}mod_profile.json", JSON.generate({ installed: [
        { name: 'RemovedMod', version: '1.0.0', full_name: 'SomeAuthor-RemovedMod' },
        { name: 'CurrentMod', version: '2.0.0', full_name: 'SomeAuthor-CurrentMod' }
      ] }))
      # A failed install left over from another example would skip the check entirely.
      SteamHydra::ModManager.record_install_failures([])
      allow(SteamHydra::LOG).to receive(:warn)
      allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod).with('SomeAuthor-RemovedMod').and_return(nil)
      allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod).with('SomeAuthor-CurrentMod').and_return({ name: 'CurrentMod', full_name: 'SomeAuthor-CurrentMod', target_version: '2.0.0' })
    end

    after do
      FileUtils.rm_rf(modprofile_directory)
    end

    it 'skips an installed mod that is missing from the mod db and keeps checking the others' do
      updates_available = nil
      expect { updates_available = SteamHydra::ModManager.updates_available_from_mod_profile(modprofile_directory: modprofile_directory) }.not_to raise_error

      expect(SteamHydra::LOG).to have_received(:warn).with(/Could not find installed mod SomeAuthor-RemovedMod in the mod db/)
      expect(SteamHydra::ModLibrary).to have_received(:check_for_named_mod).with('SomeAuthor-CurrentMod')
      expect(updates_available).to be(false)
    end

    describe 'with pinned mods' do
      around do |example|
        original_mods = ENV['Mods']
        example.run
        ENV['Mods'] = original_mods
      end

      before do
        File.write("#{modprofile_directory}mod_profile.json", JSON.generate({ installed: [
          { name: 'PinnedMod', version: '1.0.0', full_name: 'SomeAuthor-PinnedMod' }
        ] }))
        ENV['Mods'] = 'PinnedMod+1.0.0'
        allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod).with('PinnedMod', version: '1.0.0').and_return({ name: 'PinnedMod', full_name: 'SomeAuthor-PinnedMod', target_version: '1.0.0' })
        allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod).with('SomeAuthor-PinnedMod').and_return({ name: 'PinnedMod', full_name: 'SomeAuthor-PinnedMod', target_version: '2.0.0' })
      end

      def check_for_updates
        SteamHydra::ModManager.updates_available_from_mod_profile(modprofile_directory: modprofile_directory)
      end

      it 'does not report an update for a mod held at its pin while a newer version is out' do
        expect(check_for_updates).to be(false)
      end

      it 'recognises the pinned mod when its source writes the author in another case' do
        allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod).with('PinnedMod', version: '1.0.0').and_return({ name: 'PinnedMod', full_name: 'someauthor-PinnedMod', target_version: '1.0.0' })

        expect(check_for_updates).to be(false)
      end

      it 'reports an update when the installed version is not the pinned one' do
        ENV['Mods'] = 'PinnedMod+0.5.0'
        allow(SteamHydra::ModLibrary).to receive(:check_for_named_mod).with('PinnedMod', version: '0.5.0').and_return({ name: 'PinnedMod', full_name: 'SomeAuthor-PinnedMod', target_version: '0.5.0' })

        expect(check_for_updates).to be(true)
      end

      it 'still reports an update for an unpinned mod behind the latest' do
        ENV['Mods'] = 'SomeAuthor-PinnedMod'

        expect(check_for_updates).to be(true)
      end

      it 'still reports an update for a dependency that is not listed' do
        ENV.delete('Mods')

        expect(check_for_updates).to be(true)
      end
    end
  end
end
