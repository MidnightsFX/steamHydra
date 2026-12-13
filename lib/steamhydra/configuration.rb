require 'logger'
require 'uri'

module SteamHydra
  # Helps ensure that messages are sent as they are generated not on completion of command
  $stdout.sync = true

  VERSION = '0.1.1'.freeze

  SUPPORTED_SERVERS = {
    Valheim: { id: 896660, install_location: 'valheim_server_Data', name: 'Valheim' }
  }

  # The public mod sites. Strata hosts serve the same package listing, at addresses set with StrataHosts.
  MOD_SITES = {
    'thunderstore' => 'https://thunderstore.io/c/valheim/api/v1/package/',
    'hexium' => 'https://valheim.hexium.gg/api/v1/package/'
  }.freeze
  DEFAULT_MOD_SOURCES = 'strata,thunderstore,hexium'.freeze

  LOG = Logger.new($stdout)
  LOG.level = Logger::INFO

  def self.set_debug
    SteamHydra::LOG.level = Logger::DEBUG
  end

  def self.set_crossplay
    SteamHydra.set_cfg_value(:crossplay, true)
  end

  def self.set_verbose
    SteamHydra.set_cfg_value(:verbose, true)
  end

  def self.set_validate
    SteamHydra.set_cfg_value(:validate, true)
  end

  def self.set_update_mods_on_start(val)
    SteamHydra.set_cfg_value(:update_mods_on_start, val)
  end

  def self.set_auto_restart
    SteamHydra.set_cfg_value(:auto_restart, true)
  end

  def self.set_server_auto_update(val)
    SteamHydra.set_cfg_value(:server_auto_update, val)
  end

  def self.set_mod_auto_update(val)
    SteamHydra.set_cfg_value(:mod_auto_update, val)
  end

  # For testing purposes, no logging
  def self.set_fatal
    SteamHydra::LOG.level = Logger::FATAL
  end

  @config = {}
  def self.config
    return @config
  end

  def self.set_cfg_value(key, value)
    @config[key] = value
  end

  def self.check_and_set_server(server)
    if SUPPORTED_SERVERS.key?(server.capitalize.to_sym)
      SteamHydra.set_cfg_value(:server, server.capitalize)
      LOG.info("Set server type to: #{server.capitalize}")
    else
      LOG.error("Unsuppored server type provided (#{server.capitalize}), please select a supported server: #{SUPPORTED_SERVERS.keys}")
      exit 1
    end
  end

  # The places mods are downloaded from, highest priority first. Every Strata host is a source of its own.
  # A bad setting stops the startup, carrying on without a source would remove the mods that came from it.
  def self.mod_sources(order = ENV['ModSources'], strata_hosts = ENV['StrataHosts'])
    names = SteamHydra.split_list(order).map(&:downcase).uniq
    names = SteamHydra.split_list(DEFAULT_MOD_SOURCES) if names.empty?
    unknown = names - SteamHydra.split_list(DEFAULT_MOD_SOURCES)
    unless unknown.empty?
      LOG.error("ModSources has unknown mod sources: #{unknown.join(', ')}. Use any of: #{DEFAULT_MOD_SOURCES}")
      exit 1
    end

    hosts = SteamHydra.split_list(strata_hosts).map { |host| SteamHydra.strata_host_address(host) }.uniq
    LOG.warn('StrataHosts is set but ModSources does not include strata, the Strata hosts are not used.') if !hosts.empty? && !names.include?('strata')

    sources = names.flat_map do |name|
      next { id: name, listing_url: MOD_SITES[name] } unless name == 'strata'

      hosts.map do |host|
        # A host lists its downloads under its public_url, which is localhost unless its owner set it. Download from the address given here instead.
        { id: host, listing_url: "#{host}/c/valheim/api/v1/package/",
          download_url: "#{host}/api/v2/communities/valheim/packages/{owner}/{name}/{version}/download" }
      end
    end
    if sources.empty?
      LOG.error('ModSources only lists strata, but StrataHosts is empty. There is nowhere to download mods from.')
      exit 1
    end
    return sources
  end

  def self.strata_host_address(host)
    uri = URI.parse(host)
    return host.sub(%r{/+\z}, '') if uri.is_a?(URI::HTTP) && !uri.host.to_s.empty? && [uri.userinfo, uri.query, uri.fragment].none?

    raise(URI::InvalidURIError)
  rescue URI::InvalidURIError
    LOG.error("StrataHosts entry '#{host}' is not a usable address. Use the full address of the host, like https://mods.example.com")
    exit 1
  end

  def self.split_list(list)
    return list.to_s.split(',').map(&:strip).reject(&:empty?)
  end

  def self.srv_cfg(key)
    return SUPPORTED_SERVERS[SteamHydra.config[:server].to_sym][key.to_sym]
  end

  def self.set_defaults()
    # Set default configuration values
    SteamHydra.set_cfg_value(:steamcmd, '/steamcmd/steamcmd.sh')
    SteamHydra.set_cfg_value(:server_dir, '/server/')
    SteamHydra.set_cfg_value(:steamuser, 'Anonymous')
    SteamHydra.set_cfg_value(:verbose, false)
    SteamHydra.set_cfg_value(:validate, false)
    SteamHydra.set_cfg_value(:modded, false)
    SteamHydra.set_cfg_value(:update_mods_on_start, false)
    SteamHydra.set_cfg_value(:gem_dir, __dir__[0..-12])
    SteamHydra.set_cfg_value(:server_failures, 0)
    SteamHydra.set_cfg_value(:update_check_interval, 900)

    # Compose passes an empty value when the hook is missing from .env, which is the same as not setting one.
    unless ENV['DiscordHook'].to_s.strip.empty?
      SteamHydra.set_cfg_value(:message_system, :discord)
      SteamHydra.set_cfg_value(:discord, ENV['DiscordHook'])
    end

    # Default user configurations
    case SteamHydra.config[:server]
    when 'Valheim'
      save_interval = ENV['SaveInterval'].nil? ? 300 : ENV['SaveInterval'].to_i
      SteamHydra.set_cfg_value(:valheim, {world_save_interval: save_interval})
      port = ENV['Port'].nil? ? 2456 : ENV['Port'].to_i
      SteamHydra.set_cfg_value(:port, port)
      servermap = ENV['ServerMap'].nil? ? 'Niflheim' : ENV['ServerMap']
      SteamHydra.set_cfg_value(:servermap, servermap)
      if ENV['EnableMods']
        if ENV['EnableMods'].casecmp('true').zero?
          LOG.debug('Mods Enabled.')
          SteamHydra.set_cfg_value(:modded, true)
          SteamHydra.set_cfg_value(:modded_metadata, { bepinex: 'latest' })
          SteamHydra.config[:modded_metadata][:bepinex] = ENV['Modloader'].strip unless ENV['Modloader'].nil?
          SteamHydra.set_cfg_value(:mod_sources, SteamHydra.mod_sources)
          LOG.info("Mod sources, highest priority first: #{SteamHydra.config[:mod_sources].map { |source| source[:id] }.join(', ')}")
        end
      end
      SteamHydra.config[:valheim][:world_save_interval]
      
      SteamHydra.set_cfg_value(:public, 1)
      if ENV['Public']
        # Only an explicit yes lists the server, so a typo cannot publish a server meant to stay private.
        listgame = %w[true 1].include?(ENV['Public'].strip.downcase) ? 1 : 0
        SteamHydra.set_cfg_value(:public, listgame)
        LOG.warn('Public is off. An unlisted server does not answer the Steam query port, so updates and the daily restart cannot wait for players to leave.') if listgame.zero?
      end
    else
      LOG.warn("Defaults not set for this server type. Server type: #{SteamHydra.config[:server]}")
    end
    session = ENV['SessionName'].nil? ? 'SteamHydra' : ENV['SessionName']
    SteamHydra.set_cfg_value(:sessionname, session)
    serverpass = ENV['ServerPass'].nil? ? 'test1234' : ENV['ServerPass']
    SteamHydra.set_cfg_value(:serverpass, serverpass)
  end
end
