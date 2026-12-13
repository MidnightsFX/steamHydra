module SteamHydra
  module FileManipulator

    # returns the file location of the parent steamhydra folder, allowing gem local file navigation with absolute path
    def self.gem_resource_location()
      return __dir__[0..-11]
    end

    # walks the filepath and if there is no file/folder there it will generate them, does nothing if they exist
    def self.ensure_file(location, filename = nil, enfore_permissions = true)
      LOG.debug("Ensuring File/Folder: #{location}/#{filename}")
      ug_info = File.stat('/steamcmd') if enfore_permissions # Not sure the owner/group is going to always be correct for this
      folder_location = '/'
      location.split('/').each do |segment|
        next if segment == '' # skip start or end slashes

        folder_location = folder_location + segment + '/'
        next if Dir.exist?(folder_location) # do nothing if this folder exists

        Dir.mkdir(folder_location)
        File.chown(ug_info.uid, ug_info.gid, folder_location) if enfore_permissions
      end
      if filename
        # If the file does not exist make a blank one. This is primarily for first gen, when nothing exists
        unless File.exist?(location + '/' + filename)
          File.new(location + '/' + filename, 'w')
          File.chown(ug_info.uid, ug_info.gid, location + '/' + filename) if enfore_permissions
        end
      end
    end

    # Installs the required modding tools based on server type
    def self.install_modtools(staging_dir: "#{SteamHydra::FileManipulator.gem_resource_location}steamhydra/cache/modtemp", target_directory: SteamHydra.config[:server_dir])
      LOG.info('Ensuring Modtools Installed.')
      case SteamHydra.config[:server]
      when 'Valheim'
        ModLibrary.populate_game_mod_library(:valheim)
        bepInExPack_metadata = ModLibrary.check_for_named_mod("denikson-BepInExPack_Valheim", version: SteamHydra.config[:modded_metadata][:bepinex])
        if bepInExPack_metadata.nil?
          SteamHydra::FileManipulator.modtools_install_failed("none of the mod sources have the modloader", staging_dir)
          return
        end
        LOG.debug("Modtool version resolved to: #{bepInExPack_metadata[:target_version]}")
        if File.exist?("#{target_directory}modloader-#{bepInExPack_metadata[:target_version]}")
          LOG.debug("Modloader already installed.")
          return
        end

        LOG.debug("Starting download of BapInEx #{bepInExPack_metadata[:target_version]}")
        LOG.debug("Looking for BepInEx: #{bepInExPack_metadata[:version_download_url]}")
        SteamHydra::FileManipulator.ensure_file(staging_dir, nil, true)
        # The version marker below is what stops this from running again, so nothing may be written until
        # the modloader is actually in place. Otherwise the server would silently run unmodded forever.
        unless ModManager.download_mod(bepInExPack_metadata[:version_download_url], "#{staging_dir}/modloader-#{bepInExPack_metadata[:target_version]}.zip")
          SteamHydra::FileManipulator.modtools_install_failed("the modloader could not be downloaded from #{bepInExPack_metadata[:source]}", staging_dir)
          return
        end

        LOG.debug("Unzipping modtools.")
        system("unzip -o #{staging_dir}/modloader-#{bepInExPack_metadata[:target_version]}.zip -d #{staging_dir}")
        unzip_status = $?&.exitstatus
        LOG.debug("Archive unzip exit status: #{unzip_status}.")
        `rm -f #{staging_dir}/modloader-#{bepInExPack_metadata[:target_version]}.zip`
        # unzip exits 1 for warnings it recovered from, anything past that means the archive was unusable.
        if unzip_status.nil? || unzip_status > 1
          SteamHydra::FileManipulator.modtools_install_failed("the modloader archive was corrupt or incomplete", staging_dir)
          return
        end

        LOG.debug('Copying BepInEx files to correct locations.')
        copy_status = system("cp -r #{staging_dir}/BepInExPack_Valheim/* #{target_directory}") # this depends on the current packaging format of denikson/BepInExPack_Valheim
        LOG.debug("Copy status: #{copy_status}")
        unless copy_status
          SteamHydra::FileManipulator.modtools_install_failed("the modloader files could not be copied into the server directory", staging_dir)
          return
        end

        `touch #{target_directory}modloader-#{bepInExPack_metadata[:target_version]}`
        `rm -rf #{staging_dir}/*`
      else
        LOG.warn("No modloader definition found for gameserver type: #{SteamHydra.config[:server]}")
      end
    end

    # The server can still start without the modloader, it just starts unmodded. Say so loudly, the
    # install is reattempted on the next start.
    def self.modtools_install_failed(reason, staging_dir)
      LOG.error("Modtools install failed, #{reason}. The server will start without mods, the install is retried on the next restart.")
      Notifications.SendMessage("#{SteamHydra.srv_cfg(:name)} could not install its modloader, #{reason}. The server is starting without mods and will retry the install on the next restart.")
      `rm -rf #{staging_dir}/*`
    end

    # Valdiate gamefiles
    def self.validate_gamefiles(validate_status)
      return false unless validate_status

      LOG.info('Validating gamefiles, this can take a while.')
      GameController.update_install_game(true) # update/install & validate game install
      # GameController.check_mods_and_update(true) # update & validate Mods
    end

    def self.install_server(validate: false)
      installed_content = SUPPORTED_SERVERS[SteamHydra.config[:server].to_sym][:install_location]
      # Need to check if the install directories are empty first off | /server/valheim_server_Data
      LOG.debug("Checking server install: #{SteamHydra.config[:server_dir]}#{installed_content}/ #{File.directory?("#{SteamHydra.config[:server_dir]}#{installed_content}/")}")
      if File.directory?("#{SteamHydra.config[:server_dir]}#{installed_content}/")
        LOG.info("#{SteamHydra.config[:server]} directories already present, skipping install.")
        return false
      end
      # Ensure directory permissions are OK to install as steam
      LOG.info("Starting install/Update for #{SteamHydra.config[:server]}.")
      GameController.update_install_game(validate)
      LOG.info("#{SteamHydra.config[:server]} install completed.")
      return true
    end
  end
end
