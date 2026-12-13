require "open-uri"

module SteamHydra
  # Mod manager Interface
  module ModManager

    # Thunderstore intermittently fails a download with a 5xx, retry before giving up on the mod.
    DOWNLOAD_RETRIES = 10
    DOWNLOAD_RETRY_BACKOFF = 5
    # A failed install is retried on the next update check, which stops the server to do it. Back off
    # so an outage of a mod source does not bounce the server on every check.
    INSTALL_FAILURE_COOLDOWN = 3600

    @install_failed_at = nil

    def self.install_or_update_mods(update: true, server_directory: SteamHydra.config[:server_dir])
      if SteamHydra.config[:modded] != true
        LOG.warn("Mods are listed but EnableMods is not 'true', not installing any mods.") unless ENV['Mods'].nil?
        return
      end
      if ENV['Mods'].nil?
        LOG.info("No mods set, skipping mod install.")
        return
      end

      modlist = ModManager.requested_mod_list()

      case SteamHydra.config[:server]
      when 'Valheim'
        resolved_mods = []
        modlist.each do |mod_and_version|
          mod_result = nil
          if mod_and_version.length > 1
            mod_result = ModLibrary.check_for_named_mod(mod_and_version[0], version: mod_and_version[1])
          else
            mod_result = ModLibrary.check_for_named_mod(mod_and_version[0])
          end
          if mod_result.nil?
            LOG.warn("#{mod_and_version[0]} search did not result in any mods, skipping to next mod.")
            next
          end
          resolved_mods << mod_result
        end
        ModManager.valheim_install_update_remove_mod(resolved_mods, update, server_directory: server_directory)
      else
        LOG.info("Mod manager not setup to manage mods for #{SteamHydra.config[:server]}")
      end
    end

    # The entries of the Mods list as [name] or [name, pinned version]. Spaces around the commas are ignored, YAML
    # block styles fold long lists into them. An empty entry would otherwise match every mod in the mod db.
    def self.requested_mod_list()
      return ENV['Mods'].to_s.split(",").map(&:strip).reject(&:empty?).map { |mod| mod.split("+") }
    end

    # The versions the Mods list pins, by the lowercase full name of the mod each entry resolves to.
    def self.pinned_mod_versions()
      pinned_versions = {}
      ModManager.requested_mod_list().each do |mod_and_version|
        next if mod_and_version.length < 2

        mod_result = ModLibrary.check_for_named_mod(mod_and_version[0], version: mod_and_version[1])
        # The sources do not agree on the case of some author names, and the pin can come from another one than the installed copy.
        pinned_versions[mod_result[:full_name].downcase] = mod_and_version[1] unless mod_result.nil?
      end
      return pinned_versions
    end

    def self.valheim_install_update_remove_mod(targeted_mods, update, staging_directory: "#{SteamHydra::FileManipulator.gem_resource_location}steamhydra/cache/modtemp", server_directory: )
      SteamHydra::FileManipulator.ensure_file(staging_directory, nil, false)
      modprofile = ModManager.check_mod_profile(modprofile_directory: server_directory)
      currently_installed = modprofile[:installed]
      mods_to_remove = []
      mods_to_install = []
      mod_dependencies_to_install = []
      mod_dependencies = []
      mod_being_updated_message = []
      failed_mod_installs = []

      targeted_mods.each do |requested_mod|
        # Mod not yet installed
        mod_already_installed = false
        currently_installed.each do |installed_mod|
          name_match = installed_mod[:name] == requested_mod[:name]
          full_name_match = installed_mod[:full_name] == requested_mod[:full_name]
          mod_already_installed = true if name_match || full_name_match
        end
        mods_to_install << requested_mod[:name] if mod_already_installed == false
        # Mod needs an update
        currently_installed.each do |installed_mod|
          next if installed_mod[:name] != requested_mod[:name]

          if installed_mod[:version] != requested_mod[:target_version]
            mods_to_install << requested_mod[:name]
          end
        end
      end

      # We always want to lookup dependencies for managed mods, incase they change and since they are not tracked elsewhere
      targeted_mods.each do |target_mod|
        mod_metadata = ModLibrary.check_for_named_mod(target_mod[:full_name])
        # A stale mod db or a deleted package would otherwise stop every other install, update and removal.
        if mod_metadata.nil?
          LOG.warn("Could not find #{target_mod[:full_name]} in the mod db, skipping its dependency check.")
          next
        end

        mod_metadata[:dependencies].split(",").each do |dep|
          # Dependencies are owner-name-version. Names never contain "-" but team names can (LVH-IT), and so can
          # the prerelease versions on Hexium (1.4.0-beta.2).
          dep_owner, dep_name = dep.match(/\A(.+)-([^-]+)-\d+\.\d+\.\d+/)&.captures
          next if dep_name == "BepInExPack_Valheim"

          LOG.debug("Checking for requested dependency mod: #{dep_owner}-#{dep_name}")
          dep_mod_meta = ModLibrary.check_for_named_mod_by_author(dep_name, dep_owner)
          if dep_mod_meta.nil?
            LOG.warn("#{target_mod[:full_name]} requires #{dep}, which could not be found in the mod db. Skipping this dependency.")
            next
          end
          # A dependency that is also requested is managed by its own entry, otherwise a pinned version gets replaced with the latest.
          next if targeted_mods.any? { |requested_mod| requested_mod[:full_name].casecmp?(dep_mod_meta[:full_name]) }
          next if mod_dependencies.include?(dep_mod_meta)
          mod_dependencies << dep_mod_meta
          mod_dependency_already_installed = false
          currently_installed.each do |installed_mod|
            name_match = installed_mod[:name] == dep_mod_meta[:name]
            full_name_match = installed_mod[:full_name] == dep_mod_meta[:full_name]
            # If the installed dependency does not match the latest version of the dependency, it needs an update
            # this only applies for inferred dependencies. Since defined ones will be selected in the targed_mods update loop
            if name_match || full_name_match
              # LOG.info("#{installed_mod[:name]} check: (#{name_match} || #{full_name_match}) && #{installed_mod[:version]} == #{dep_mod_meta[:target_version]}")
              if installed_mod[:version] == dep_mod_meta[:target_version]
                mod_dependency_already_installed = true
                # LOG.info("Found #{installed_mod[:name]} at correct version, no install/update needed.");
              end
              break
            end
          end
          next if mod_dependency_already_installed == true || mod_dependencies_to_install.include?(dep_mod_meta[:name])
          mod_dependencies_to_install << dep_mod_meta[:name]
        end
      end

      unless currently_installed.empty?
        modprofile[:installed].each do |mod_entry|
          keep_mod = false
          # Don't remove requested mods
          targeted_mods.each do |target_mod_entry|
            name_match = target_mod_entry[:name] == mod_entry[:name]
            full_name_match = target_mod_entry[:full_name] == mod_entry[:full_name]
            keep_mod = true if name_match || full_name_match
          end
          # Don't remove dependencies that are required
          # This does mean that if a mod removes a dependency it will be removed here.
          mod_dependencies.each do |dep_mod|
            name_match = dep_mod[:name] == mod_entry[:name]
            full_name_match = dep_mod[:full_name] == mod_entry[:full_name]
            keep_mod = true if name_match || full_name_match
          end
          next if keep_mod == true

          mods_to_remove << mod_entry[:name]
        end
      end
      
      # A mod that could not be found may be on a source whose list was never read. Removing it would cost the world everything built with it.
      unread_sources = mods_to_remove.empty? ? [] : ModLibrary.unread_sources()
      unless unread_sources.empty?
        LOG.warn("Not removing #{mods_to_remove} until the mod list of #{unread_sources.map { |source| source[:id] }.join(', ')} can be read.")
        mods_to_remove = []
      end

      LOG.info("Mod installs Requested: #{mods_to_install}") unless mods_to_install.empty?
      LOG.info("Mod dependencies are required and will also be installed: #{mod_dependencies_to_install}") unless mod_dependencies_to_install.empty?
      LOG.info("Mods no longer managed, being removed: #{mods_to_remove}") unless mods_to_remove.empty?

      unless mod_dependencies_to_install.empty?
        LOG.info("Dependency installs started.")
        mod_dependencies.uniq.each do |mod|
          unless ModManager.install_mod(mod, staging_directory, server_directory)
            failed_mod_installs << mod[:name]
            next
          end

          mod_being_updated_message << "#{mod[:name]}-[#{mod[:target_version]}](#{mod[:version_download_url]})\n"
          modprofile[:installed] << { name: mod[:name], version: mod[:target_version], full_name: mod[:full_name] }
        end
      end

      LOG.info("Requested Mod installs starting.") unless mods_to_install.empty?
      mods_to_install.each do |mod_to_install|
        targeted_mods.each do |requested_mod|
          next if requested_mod[:name] != mod_to_install

          unless ModManager.install_mod(requested_mod, staging_directory, server_directory)
            failed_mod_installs << requested_mod[:name]
            next
          end

          mod_being_updated_message << "#{requested_mod[:name]}-[#{requested_mod[:target_version]}](#{requested_mod[:version_download_url]})\n"
          modprofile[:installed] << { name: requested_mod[:name], version: requested_mod[:target_version], full_name: requested_mod[:full_name] }
        end
      end

      # Delete the plugin folders of any mods that are being removed
      unless mods_to_remove.empty?
        LOG.info("Removing mods unmanaged mods.")
        mods_to_remove.each do |mod|
          LOG.debug("Removing #{mod}.")
          `rm -rf #{server_directory}BepInEx/plugins/#{mod}`
          modprofile[:installed].delete_if {|m| m[:name] == mod}
        end
      end

      ModManager.record_install_failures(failed_mod_installs)
      message_mod_updates(mod_being_updated_message, mods_to_remove, failed_mod_installs)
      # Write out all of the mod profile changes so we know the current state of things for next time- regardless of container status
      ModManager.update_mod_profile(modprofile, modprofile_directory: server_directory)
    end

    def self.message_mod_updates(mod_being_updated_message, mods_to_remove, failed_mod_installs = [])
      return if mod_being_updated_message.empty? && mods_to_remove.empty? && failed_mod_installs.empty?

      message = ""
      if !mod_being_updated_message.empty?
        message += "The following mods were updated.\n"
        mod_being_updated_message.each do |new_mod_version|
          message += new_mod_version
        end
      end

      if !mods_to_remove.empty?
        message += "The following mods were removed\n"
        mods_to_remove.each do |rm_mod|
          message += "#{rm_mod}\n"
        end
      end

      if !failed_mod_installs.empty?
        message += "The following mods could not be downloaded or extracted and will be retried later\n"
        failed_mod_installs.each do |failed_mod|
          message += "#{failed_mod}\n"
        end
      end

      LOG.info("Sending updated mods message.")
      Notifications.SendMessage(message);
    end

    def self.check_mod_profile(modprofile_directory: SteamHydra.config[:server_dir])
      if !File.exist?("#{modprofile_directory}mod_profile.json")
        File.new("#{modprofile_directory}mod_profile.json", "w")
      end
      modprofile = File.read("#{modprofile_directory}mod_profile.json")
      if modprofile.empty?
        modprofile = { installed: [] }
      else
        modprofile = JSON.parse(modprofile, symbolize_names: true)
      end
      LOG.debug("returning modprofile: #{modprofile}")
      return modprofile
    end

    def self.update_mod_profile(mod_profile_data, modprofile_directory: SteamHydra.config[:server_dir])
      current_install_metadata = {}
      mod_profile_data[:installed].each do |entry|
        # we always take the key because the newest versions are always listed at the bottom
        current_install_metadata[entry[:name]] = entry
      end
      mod_profile_data[:installed] = []
      current_install_metadata.each do |key, value|
        mod_profile_data[:installed] << value
      end

      File.write("#{modprofile_directory}mod_profile.json", JSON.pretty_generate(mod_profile_data))
    end

    def self.updates_available_from_mod_profile(modprofile_directory: SteamHydra.config[:server_dir])
      return false if !File.exist?("#{modprofile_directory}mod_profile.json")
      # bail if there is no mod profile to base updates on

      # A failed install leaves the mod out of the profile, so the check below would never notice it is
      # missing. Report the pending retry instead once the cooldown has passed.
      unless @install_failed_at.nil?
        if ModManager.in_install_failure_cooldown?
          LOG.info("Mods failed to install recently, waiting before retrying them.")
          return false
        end

        LOG.info("Retrying the mods that failed to install earlier.")
        return true
      end

      modprofile = JSON.parse(File.read("#{modprofile_directory}mod_profile.json"), symbolize_names: true)
      pinned_versions = ModManager.pinned_mod_versions()
      updates_available = false
      modprofile[:installed].each do |mod|
        moddb = ModLibrary.check_for_named_mod(mod[:full_name])
        # A deleted package or a stale mod db would otherwise stop the update check for every other mod.
        if moddb.nil?
          LOG.warn("Could not find installed mod #{mod[:full_name]} in the mod db, skipping its update check.")
          next
        end
        # A pinned mod stays on its pin. Comparing it to the latest would restart the server on every check, with nothing to install.
        target_version = pinned_versions.fetch(mod[:full_name].downcase, moddb[:target_version])
        LOG.info("Checking for #{mod[:full_name]} updates: current #{mod[:version]} -> #{target_version} | #{mod[:version].strip != target_version.strip}");
        updates_available = true if "#{mod[:version].strip}" != "#{target_version.strip}"
      end
      return updates_available
    end

    # Downloads and installs a single mod. Returns false when the download or the extraction failed, the
    # mod is then left out of the mod profile so the next update check picks it up again.
    def self.install_mod(mod, staging_directory, server_directory)
      LOG.info("Starting Mod install: #{mod[:name]} #{mod[:target_version]} from #{mod[:source]}")
      # Anything a previously failed mod left behind would get copied into this mods plugin folder.
      ModManager.clear_staging_directory(staging_directory)
      return false unless download_mod(mod[:version_download_url], "#{staging_directory}/#{mod[:name]}.zip")

      return extract_and_move_mod(staging_directory, mod[:name], server_directory: server_directory)
    end

    def self.clear_staging_directory(staging_directory)
      `rm -rf #{staging_directory}/*`
    end

    def self.record_install_failures(failed_mod_installs)
      if failed_mod_installs.empty?
        @install_failed_at = nil
        return
      end

      @install_failed_at = Time.now.to_i
      LOG.warn("Mods that could not be installed: #{failed_mod_installs}. Retrying in #{INSTALL_FAILURE_COOLDOWN} seconds.")
    end

    # Installing mods stops the server, so retrying a download that keeps failing on every
    # update check would keep bouncing it. Hold off until the cooldown expires.
    def self.in_install_failure_cooldown?()
      return false if @install_failed_at.nil?
      return false if (Time.now.to_i - @install_failed_at) >= INSTALL_FAILURE_COOLDOWN

      return true
    end

    # Returns false once the retries are exhausted. Thunderstore fails downloads with a 5xx often enough
    # that it should not take the whole supervisor down with it.
    def self.download_mod(url, destination_file)
      LOG.debug("Downloading file: #{url} to #{destination_file}")
      tries = 0
      loop do
        tries += 1
        begin
          URI.open(url, open_timeout: 30, read_timeout: 120) do |download|
            IO.copy_stream(download, destination_file)
          end
          raise("the downloaded archive is empty") if File.size(destination_file).zero?

          LOG.debug("Download complete.")
          return true
        rescue => e
          # A partial download only shows up later as a failed extraction, drop it so nothing uses it.
          File.delete(destination_file) if File.exist?(destination_file)
          LOG.warn("Download of #{url} failed (attempt #{tries} of #{DOWNLOAD_RETRIES}): #{e}")
          if tries >= DOWNLOAD_RETRIES
            LOG.error("Unable to download #{url}. Retries exceeded.")
            return false
          end

          sleep(DOWNLOAD_RETRY_BACKOFF * tries)
        end
      end
    end

    # Returns false when the archive could not be extracted, the mod is left uninstalled rather than
    # half copied into the plugins folder.
    def self.extract_and_move_mod(staging_directory, modname, server_directory: SteamHydra.config[:server_dir])
      LOG.debug("unzip -o #{staging_directory}/#{modname}.zip")
      system("unzip -o #{staging_directory}/#{modname}.zip -d #{staging_directory}")
      unzip_status = $?&.exitstatus
      LOG.debug("Archive unzip exit status: #{unzip_status}.")
      `rm -f #{staging_directory}/#{modname}.zip`
      # unzip exits 1 for warnings it recovered from, anything past that means the archive was unusable.
      if unzip_status.nil? || unzip_status > 1
        LOG.error("Could not extract #{modname}, the archive was corrupt or incomplete. Skipping this mod.")
        ModManager.clear_staging_directory(staging_directory)
        return false
      end

      mod_folder_files = Dir.children(staging_directory)
      if mod_folder_files.empty?
        LOG.error("#{modname} extracted to an empty folder, there is nothing to install. Skipping this mod.")
        return false
      end

      FileManipulator.ensure_file("#{server_directory}BepInEx/plugins/#{modname}" ,nil, false)

      if mod_folder_files.include?("plugins")
        LOG.debug("Copying plugins to BepInEx.")
        `cp -r #{staging_directory}/plugins/ #{server_directory}BepInEx/plugins/#{modname}`
      end
      if mod_folder_files.include?("config")
        LOG.debug("Copying configs to BepInEx.")
        `cp -r #{staging_directory}/config/ #{server_directory}BepInEx/config`
      end

      LOG.debug("Copying files to modfolder in plugins #{modname}")
      mod_folder_files.each do |file_folder|
        next if file_folder == "plugins" || file_folder == "config"
        `cp -r #{staging_directory}/#{file_folder} #{server_directory}BepInEx/plugins/#{modname}/#{file_folder}`
      end

      LOG.debug("#{modname} extraction and move complete. Cleaning folder.")
      ModManager.clear_staging_directory(staging_directory)
      return true
    end
  end
end
