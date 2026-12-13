module SteamHydra
  # Controls gameserver application, delegates for hyper specific requirements
  module GameController
    def self.start_server_thread()
      LOG.debug("Starting Server with: #{SteamHydra.config[:start_server_cmd]}")
      Notifications.SendMessage("Starting Server");
      thread = Thread.new {
        system("#{SteamHydra.config[:start_server_cmd]}")
        LOG.info("Server Parent thread exiting.")
      }
      sleep 10
      SteamHydra.set_cfg_value(:server_thread, thread)
      running_processes = `ps h -eo pid,ppid,args`
      pid = nil
      LOG.debug("Checking processes: \n #{running_processes}") if SteamHydra.config[:verbose]
      running_processes.split("\n").each do |entry|
        next if entry.include?('/usr/local/bin/ruby') # don't want to kill the supervisor
        next if entry.include?('ps h -eo pid,ppid,args') # we don't need to try to kill the ps we just requested
        next unless entry.include?('valheim_server.x86_64') # we really just want the actual running server

        elements = entry.split(' ')
        LOG.debug("Valheim Server PID: #{elements[0]}")
        pid = elements[0]
      end
      LOG.info("Server pid #{pid}")
      LOG.error("Server pid not detected, server not running.") if pid.nil?
      set_server_pid(pid)
      return pid
    end

    def self.set_server_pid(pid)
      LOG.debug("Setting server pid #{pid} setting file #{SteamHydra.config[:server_dir]}server_pid")
      SteamHydra.set_cfg_value(:server_pid, pid)
      File.write("#{SteamHydra.config[:server_dir]}server_pid", "#{pid}")
    end

    # Kills the server thread and checks for any processes hanging around
    def self.stop_server_thread()
      Notifications.SendMessage("Stopping Server");
      pid_status = `ps h -o pid,ppid,args #{SteamHydra.config[:server_pid]}`
      server_alive = !pid_status.empty?
      LOG.debug("Is the server thread alive? #{server_alive}")
      kp1 = "kill -s SIGINT #{SteamHydra.config[:server_pid]}"
      `#{kp1}`
      sleep 180
      pid = `cat /server/server_pid`
      kp2 = "kill -s SIGINT #{pid}"
      `#{kp2}`
      Thread.kill(SteamHydra.config[:server_thread])
      remaining_processes = `ps -eo pid,ppid,args`
      LOG.debug("Remaining processes: \n #{remaining_processes}") if SteamHydra.config[:verbose]
    end

    # Checks for updates for the Game server, returns status based on the update information.
    def self.check_for_server_updates(startup = false)
      if startup && SteamHydra.config[:update_mods_on_start] == false
        LOG.info("Skipping first mod update check.")
        return status_details = { server_update: false, mod_updates: false }
      end

      status_details = { server_update: false, mod_updates: false }
      if SteamHydra.config[:server_auto_update] == true
        # Compare against the build steamcmd actually installed, so an update that did not land is retried on the next check.
        status_details[:latest_build] = GameController.get_game_metadata()['buildid']
        status_details[:installed_build] = GameController.installed_build_id()
        LOG.debug("Comparing Build ID for game update: #{status_details[:latest_build]} != #{status_details[:installed_build]}")
        if !status_details[:latest_build].nil? && status_details[:latest_build] != status_details[:installed_build]
          status_details[:server_update] = true
        end
      end
      
      if SteamHydra.config[:mod_auto_update] == true && SteamHydra.config[:modded] == true 
        # This updates the all available mod metadata from the mod sources
        ModLibrary.populate_game_mod_library(:valheim, true)
        status_details[:mod_updates] = ModManager.updates_available_from_mod_profile
      end
      LOG.info("Update Status for #{SteamHydra.srv_cfg(:name)}: #{status_details}")
      return status_details
    end

    def self.get_game_metadata(update_server_stored_data = true)
      current_build = {}
      begin
        steam_resp = Request.make(
          host: 'https://api.steamcmd.net',
          path: "/v1/info/#{SteamHydra.srv_cfg(:id)}",
          headers: { "Content-Type" => "application/x-www-form-urlencoded" },
          method: :get
        )
        raise('bad response from server') if steam_resp[:status] != 200

        app_details = JSON.parse(steam_resp[:body])
        current_build = app_details['data'][SteamHydra.srv_cfg(:id).to_s]['depots']['branches']['public']
        LOG.debug("Retrieved Current Build info: #{current_build}")
        if update_server_stored_data
          SteamHydra.set_cfg_value(:build_id, current_build['buildid'])
          SteamHydra.set_cfg_value(:build_datetime, current_build['timeupdated'])
        end
      rescue
        LOG.warn("Bad response from steam API server, using the last known build (#{SteamHydra.config[:build_id] || 'none'}) for update checking.")
        current_build = {
          'buildid' => SteamHydra.config[:build_id],
          'timeupdated' => SteamHydra.config[:build_datetime]
        }
      end
      return current_build
    end

    # Install/update &/or validate game install
    # Returns true when steamcmd succeeds and, if expected_build is provided, that build is what ended up installed.
    def self.update_install_game(validate = false, expected_build: nil)
      return true if GameController.run_steamcmd_update(validate, expected_build)
      # steamcmd patches from the installed build's depot manifests. Once that build is off the public branch Steam denies access to them
      # and the update fails (state 0x6). Without an app manifest steamcmd validates the installed files against the new build instead.
      if GameController.remove_app_manifest()
        return true if GameController.run_steamcmd_update(true, expected_build)
      end

      Notifications.SendMessage("#{SteamHydra.srv_cfg(:name)} update failed. Installed build: #{GameController.installed_build_id() || 'none'}, expected build: #{expected_build || 'latest'}. Check the server logs for the steamcmd output.")
      return false
    end

    # Runs steamcmd app_update, returns true when it succeeds and, if expected_build is provided, that build is what ended up installed.
    def self.run_steamcmd_update(validate, expected_build)
      val_cmd = 'validate' if validate
      # app_info_update refreshes steamcmd's cached app info so it sees the latest build.
      cmd = GameController.build_steamcmd_request("+app_info_update 1 +app_update #{SteamHydra.srv_cfg(:id)} #{val_cmd}")
      # TODO: Ensure that game is not running during the update | This should never be true, but we should ensure thats the case...
      output = `#{cmd} 2>&1`
      steamcmd_status = $?
      installed_build = GameController.installed_build_id()
      LOG.debug("Updating #{SteamHydra.srv_cfg(:name)}: #{output}")
      if steamcmd_status.success? && (expected_build.nil? || installed_build == expected_build)
        LOG.info("Updates Completed! Installed build: #{installed_build}")
        return true
      end

      LOG.warn("#{SteamHydra.srv_cfg(:name)} update failed. steamcmd #{steamcmd_status}, installed build: #{installed_build || 'none'}, expected build: #{expected_build || 'latest'}")
      LOG.warn("steamcmd output (last 40 lines):\n#{output.lines.last(40).join}")
      # steamcmd only prints the state it failed in, the reason is written to its content log.
      content_log = "#{Dir.home}/Steam/logs/content_log.txt"
      LOG.warn("steamcmd content log (last 20 lines):\n#{File.readlines(content_log).last(20).join}") if File.exist?(content_log)
      return false
    end

    # Removes the app manifest, returns false if there was none.
    def self.remove_app_manifest()
      manifest = GameController.app_manifest_path()
      return false unless File.exist?(manifest)

      LOG.warn("Removing #{manifest} and retrying, steamcmd will validate the installed files against the latest build.")
      File.delete(manifest)
      return true
    end

    # Reads the build steamcmd last finished installing from the app manifest, nil if the game is not installed.
    def self.installed_build_id()
      manifest = GameController.app_manifest_path()
      return nil unless File.exist?(manifest)

      return File.read(manifest)[/"buildid"\s+"(\d+)"/, 1]
    end

    def self.app_manifest_path()
      return "#{SteamHydra.config[:server_dir]}steamapps/appmanifest_#{SteamHydra.srv_cfg(:id)}.acf"
    end

    def self.build_steamcmd_request(request)
      full_request = []
      full_request << "#{SteamHydra.config[:steamcmd]} +@sSteamCmdForcePlatformType linux +force_install_dir /server +@ShutdownOnFailedCommand 1 +@NoPromptForPassword 1 +login #{SteamHydra.config[:steamuser]}"
      full_request << request.to_s
      full_request << '+quit'
      req = full_request.join(' ')
      LOG.debug("Built request: #{req}")
      return req
    end
  end
end
