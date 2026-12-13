RSpec.describe SteamHydra::Supervisor do
  describe 'main_loop' do
    around do |example|
      original_modded = SteamHydra.config[:modded]
      original_update = SteamHydra.config[:update_mods_on_start]
      example.run
      SteamHydra.set_cfg_value(:modded, original_modded)
      SteamHydra.set_cfg_value(:update_mods_on_start, original_update)
    end

    before do
      SteamHydra.set_fatal
      SteamHydra.check_and_set_server('Valheim')
      allow(SteamHydra::FileManipulator).to receive(:install_server).and_return(false)
      allow(SteamHydra::FileManipulator).to receive(:install_modtools)
      allow(SteamHydra::FileManipulator).to receive(:validate_gamefiles)
      allow(SteamHydra::FileManipulator).to receive(:ensure_file)
      allow(SteamHydra::ModLibrary).to receive(:set_create_moddb_persisted_cache)
      allow(SteamHydra::ModLibrary).to receive(:populate_game_mod_library)
      allow(SteamHydra::ModManager).to receive(:install_or_update_mods)
      allow(SteamHydra::StartupManager).to receive(:set_startup_cmd_by_server_type)
      allow(SteamHydra::Supervisor).to receive(:run_server)
    end

    it 'does not refresh the mod db on start for a server without mods, which has no mod db' do
      SteamHydra.set_cfg_value(:modded, false)
      SteamHydra.set_update_mods_on_start(true)

      SteamHydra::Supervisor.main_loop({})

      expect(SteamHydra::ModLibrary).not_to have_received(:populate_game_mod_library)
    end

    it 'refreshes the mod db on start for a server with mods' do
      SteamHydra.set_cfg_value(:modded, true)
      SteamHydra.set_update_mods_on_start(true)

      SteamHydra::Supervisor.main_loop({})

      expect(SteamHydra::ModLibrary).to have_received(:populate_game_mod_library).with(:valheim, true)
    end
  end

  describe 'refresh_pending_update' do
    before do
      allow(SteamHydra::LOG).to receive(:info)
    end

    it 'keeps the pending updates when the refreshed check no longer reports them' do
      allow(SteamHydra::GameController).to receive(:check_for_server_updates).and_return({ server_update: false, mod_updates: false })

      refreshed = SteamHydra::Supervisor.refresh_pending_update({ server_update: true, mod_updates: true, latest_build: '100' })

      expect(refreshed).to include(server_update: true, mod_updates: true, latest_build: '100')
    end

    it 'targets the latest build found by the refreshed check' do
      allow(SteamHydra::GameController).to receive(:check_for_server_updates).and_return({ server_update: true, mod_updates: false, latest_build: '200' })

      refreshed = SteamHydra::Supervisor.refresh_pending_update({ server_update: true, mod_updates: false, latest_build: '100' })

      expect(refreshed).to include(server_update: true, latest_build: '200')
    end
  end

  describe 'update_strategy' do
    before do
      SteamHydra.set_fatal
      SteamHydra.check_and_set_server('Valheim')
      SteamHydra.set_server_auto_update(true)
      SteamHydra.set_mod_auto_update(true)
      # Refresh on every player check so the wait loop does not need to run for real.
      SteamHydra.set_cfg_value(:update_check_interval, 0)
      allow(SteamHydra::Supervisor).to receive(:sleep)
      allow(SteamHydra::GameController).to receive(:stop_server_thread)
      allow(SteamHydra::GameController).to receive(:start_server_thread)
      allow(SteamHydra::GameController).to receive(:update_install_game)
      allow(SteamHydra::ModManager).to receive(:install_or_update_mods)
    end

    after do
      SteamHydra.set_cfg_value(:update_check_interval, 900)
    end

    it 'refreshes the pending update while players are online and applies it once they leave' do
      # A mod update starts the wait, a server build is released while players are still online.
      allow(SteamHydra::GameController).to receive(:check_for_server_updates).and_return(
        { server_update: false, mod_updates: true },
        { server_update: true, mod_updates: true, latest_build: '200' }
      )
      allow(SteamHydra::SteamQueries).to receive(:check_for_active_players).and_return(true, false)

      SteamHydra::Supervisor.update_strategy()

      expect(SteamHydra::GameController).to have_received(:check_for_server_updates).twice
      expect(SteamHydra::GameController).to have_received(:update_install_game).with(true, expected_build: '200')
      expect(SteamHydra::ModManager).to have_received(:install_or_update_mods).once
    end

    it 'does not refresh when the server is already empty' do
      allow(SteamHydra::GameController).to receive(:check_for_server_updates).and_return({ server_update: false, mod_updates: true })
      allow(SteamHydra::SteamQueries).to receive(:check_for_active_players).and_return(false)

      SteamHydra::Supervisor.update_strategy()

      expect(SteamHydra::GameController).to have_received(:check_for_server_updates).once
      expect(SteamHydra::ModManager).to have_received(:install_or_update_mods).once
    end
  end
end
