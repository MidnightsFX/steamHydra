require 'tmpdir'

RSpec.describe SteamHydra do
  describe 'thunderstore_manager' do
    WebMock.allow_net_connect!

    it 'can request packages for a community' do
      SteamHydra.set_debug
      modlist = SteamHydra::ThunderstoreAPI.get_available_modlist('valheim')
      # File.open("test.json", "w") do |file|
      #   modlist.each do |mod_entry|
      #     file.write("#{mod_entry}\n")
      #   end
      # end

    end

    it 'Builds the local mod database', :moddb do
      #File.write("test.json", modlist)
      # puts JSON.pretty_generate(modlist)
      SteamHydra::ModLibrary.create_modtables_if_missing
    end

    it 'queries the local mod_db' do
      mod_result = SteamHydra::ModLibrary.thunderstore_check_for_named_mod("ValheimArmory")
      puts "Mod: #{mod_result}"
    end

    it 'updates the local moddb', :update_moddb do
      SteamHydra.set_debug
      SteamHydra::ModLibrary.set_internal_moddb
      SteamHydra::ModLibrary.create_modtables_if_missing
      SteamHydra::ModLibrary.populate_game_mod_library(:valheim, true, false)
    end

    it 'checks the local modprofile cache' do 
      puts SteamHydra::ModManager.check_mod_profile
    end

    it 'downloads and installs modfiles that are managed, removes unmanaged ones', :modtest do
      SteamHydra.set_debug
      ENV['Mods'] = "ValheimFortress,ValheimArmory,EpicLoot+0.9.20,LVH-IT-UseEquipmentInWater,Smoothbrain-CreatureLevelAndLootControl+4.5.11"
      SteamHydra.check_and_set_server("Valheim")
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
      allow(SteamHydra::ModLibrary).to receive(:thunderstore_check_for_named_mod).with('SomeAuthor-ModWithDeps').and_return(requested_mod)
      allow(SteamHydra::ModLibrary).to receive(:thunderstore_check_for_named_mod_by_author).with('RemovedDep', 'SomeAuthor').and_return(nil)
      allow(SteamHydra::ModLibrary).to receive(:thunderstore_check_for_named_mod_by_author).with('AvailableDep', 'SomeAuthor').and_return(available_dep)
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
      allow(SteamHydra::ModLibrary).to receive(:thunderstore_check_for_named_mod).with('SomeAuthor-ModWithDeps').and_return(nil)

      expect { run_mod_pass(server_directory) }.not_to raise_error

      expect(SteamHydra::LOG).to have_received(:warn).with(/Could not find SomeAuthor-ModWithDeps in the mod db/)
      expect(SteamHydra::ModManager).to have_received(:install_mod).with(requested_mod, anything, server_directory)
      expect(installed_mod_names(server_directory)).to contain_exactly('ModWithDeps')
    end

    it 'looks up a dependency from a team whose name contains a hyphen by its full team name' do
      hyphenated_team_dep = { name: 'UseEquipmentInWater', owner: 'LVH-IT', full_name: 'LVH-IT-UseEquipmentInWater', target_version: '0.2.4',
                              version_download_url: 'https://thunderstore.io/package/download/LVH-IT/UseEquipmentInWater/0.2.4/', dependencies: '' }
      allow(SteamHydra::ModLibrary).to receive(:thunderstore_check_for_named_mod).with('SomeAuthor-ModWithDeps')
        .and_return(requested_mod.merge(dependencies: 'denikson-BepInExPack_Valheim-5.4.2202,LVH-IT-UseEquipmentInWater-0.2.4'))
      allow(SteamHydra::ModLibrary).to receive(:thunderstore_check_for_named_mod_by_author).with('UseEquipmentInWater', 'LVH-IT').and_return(hyphenated_team_dep)

      expect { run_mod_pass(server_directory) }.not_to raise_error

      expect(SteamHydra::ModLibrary).to have_received(:thunderstore_check_for_named_mod_by_author).with('UseEquipmentInWater', 'LVH-IT')
      expect(SteamHydra::ModLibrary).not_to have_received(:thunderstore_check_for_named_mod_by_author).with('BepInExPack_Valheim', anything)
      expect(SteamHydra::LOG).not_to have_received(:warn)
      expect(SteamHydra::ModManager).to have_received(:install_mod).with(hyphenated_team_dep, anything, server_directory)
      expect(installed_mod_names(server_directory)).to contain_exactly('ModWithDeps', 'UseEquipmentInWater')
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
      allow(SteamHydra::ModLibrary).to receive(:thunderstore_check_for_named_mod).with('SomeAuthor-RemovedMod').and_return(nil)
      allow(SteamHydra::ModLibrary).to receive(:thunderstore_check_for_named_mod).with('SomeAuthor-CurrentMod').and_return({ name: 'CurrentMod', full_name: 'SomeAuthor-CurrentMod', target_version: '2.0.0' })
    end

    after do
      FileUtils.rm_rf(modprofile_directory)
    end

    it 'skips an installed mod that is missing from the mod db and keeps checking the others' do
      updates_available = nil
      expect { updates_available = SteamHydra::ModManager.updates_available_from_mod_profile(modprofile_directory: modprofile_directory) }.not_to raise_error

      expect(SteamHydra::LOG).to have_received(:warn).with(/Could not find installed mod SomeAuthor-RemovedMod in the mod db/)
      expect(SteamHydra::ModLibrary).to have_received(:thunderstore_check_for_named_mod).with('SomeAuthor-CurrentMod')
      expect(updates_available).to be(false)
    end
  end
end
