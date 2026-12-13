module SteamHydra
  # Client for the thunderstore package listing API, which Hexium and Strata hosts serve as well
  module ThunderstoreAPI

    # This is an extremely slow call and as such we want to cache/store the data as much as possible
    # Returns nil when the listing could not be read.
    def self.get_available_modlist(listing_url)
      modlist = Request.make(
        host: listing_url,
        path: '',
        method: :get,
        headers: {
          'Content-Type' => 'application/json',
          'accept' => 'application/json'
        }
      )
      return nil if modlist.nil?

      # Redirects are not followed, so a host moved to another address ends up here.
      raise("answered #{modlist[:status]}") if modlist[:status] != 200

      packages = JSON.parse(modlist[:body])
      raise('did not answer with a list of mods') unless packages.is_a?(Array)

      return packages
    rescue => e
      LOG.error("Failed to read the mod list at #{listing_url}: #{e}")
      return nil
    end

    def self.get_communities()
      communities = Request.make(
        host: 'https://thunderstore.io',
        path: '/api/experimental/community/',
        method: :get,
        headers: {
          'Content-Type' => 'application/json',
          'accept' => 'application/json'
        }
      )
      return JSON.parse(communities[:body])
    end
  end
end
