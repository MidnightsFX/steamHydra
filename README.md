# steamhydra

Steam Hydra is designed to provide simple, similar and orchestrated management of steam game servers. Steam game servers are great! Except for all of the dependencies, updates, mod-updates and such that you will need to do in order to keep your server up to date and running!

Included in this repo will be a variety of dockerfiles which are designed to customize the deployment of this gem to manage specific game servers. Currently supported:
* Valheim

## Defining a server

For actual deployments, it is suggested to either deploy to a kubernetes cluster or use docker-compose.

A server is defined in three places:

* `command` sets how steamhydra manages the server: updates, restarts and logging. See [Command flags](#command-flags).
* `environment` sets up the game server itself: name, world, password and mods. See [Environment variables](#environment-variables).
* The `/server` volume holds everything on disk. See [What is on disk](#what-is-on-disk).

Here is an example `docker-compose.yaml`:

```yaml
services:
  valheim:
    image: midnightsfx/steamhydra-valheim:0.9.0
    command: start Valheim --auto_updateserver=true --auto_updatemods=true --auto_restart=true
    restart: unless-stopped
    stop_grace_period: 130s
    environment:
      SessionName: 'My Valheim Server'
      ServerMap: 'myworld'
      ServerPass: 'change-me'
      SaveInterval: 300
      EnableMods: 'true'
      Modloader: 'latest'
      Mods: 'RandyKnapp-EpicLoot,MidnightMods-ValheimArmory,shudnal-MyLittleUI'
      DiscordHook: ${DISC_HOOK}
    ports:
      - 2456:2456
      - 2456:2456/udp
      - 2457:2457
      - 2457:2457/udp
      - 2458:2458
      - 2458:2458/udp
    volumes:
      - ./valheim-server:/server/
```

`${DISC_HOOK}` is read from a `.env` file next to the compose file, which keeps the webhook out of the compose file:

```
DISC_HOOK=https://discord.com/api/webhooks/your-webhook
```

Start the server and follow its logs with:

```bash
docker compose up -d
```

```bash
docker compose logs -f valheim
```

The first start takes a while, because it downloads the game server, the modloader and your mods.

`stop_grace_period` matters. When the container is stopped, steamhydra tells the game to save and shut down, then waits 120 seconds before exiting. By default Docker kills the container after 10 seconds or less, which can cut that save short.

### Environment variables

| Variable | Default | Description |
| --- | --- | --- |
| `SessionName` | `SteamHydra` | The server name players see. |
| `ServerMap` | `Niflheim` | The world name. Each world is saved in its own folder, so changing this starts a new world and leaves the old one on disk. |
| `ServerPass` | `test1234` | The join password. Always set this. On a public server it must be at least 5 characters and cannot appear in the world name or seed, otherwise the game exits on startup. |
| `Port` | `2456` | The game port. The port above it is the Steam query port. If you change this, change the published `ports` to match. |
| `SaveInterval` | `300` | Seconds between world saves. |
| `EnableMods` | off | Set to `'true'` to turn on mod support. Other values, including `'1'`, leave mods off. |
| `Modloader` | `latest` | The BepInEx version to install. See [Modloader](#modloader). |
| `Mods` | none | Comma-separated list of mods to install. See [Mods](#mods). |
| `StrataHosts` | none | Comma-separated addresses of the Strata hosts to download mods from. See [Mod sources](#mod-sources). |
| `ModSources` | `strata,thunderstore,hexium` | Where mods are downloaded from, highest priority first. See [Mod sources](#mod-sources). |
| `DiscordHook` | none | Discord webhook URL for notifications. See [Notifications](#notifications). |
| `Public` | `true` | Whether the server is listed publicly. Only `'true'` and `'1'` list it, any other value unlists it. Players can still join an unlisted server by its address, but see [Unlisted servers](#unlisted-servers) first. |

### Command flags

The command is `start Valheim` followed by any of these flags. Turn a flag on or off with `--flag=true` or `--flag=false`.

| Flag | Default | Description |
| --- | --- | --- |
| `--auto_updateserver` | `false` | Update the game server when a new build is released. See [Auto updates](#auto-updates). |
| `--auto_updatemods` | `false` | Update mods when new versions are released. See [Auto updates](#auto-updates). |
| `--update_check_interval` | `900` | Seconds between update checks. |
| `--update_mods_on_start`, `-u` | `false` | Refresh the mod lists of all [mod sources](#mod-sources) on every start, before mods are installed. Also lets `--auto_updateserver` check for a game update on start. |
| `--validate`, `-v` | `false` | Run a steamcmd validate of the game files on every start, which also installs the latest game build. Mods are not validated. |
| `--auto_restart` | `false` | Restart the game if its process dies. See [Crashes](#crashes). |
| `--crossplay` | `false` | Start the game in crossplay mode. |
| `--status_interval` | `30` | Seconds between checks that the game process is still running. |
| `--showstatus` | `true` | Log each of those checks. They are logged at debug level, so this only shows output with `--debug`. |
| `--debug` | `false` | Turn on debug logging. |
| `--verbose` | `false` | Add more detail to the debug logs. |

### What is on disk

Everything lives in the volume mounted at `/server`, so it survives the container being replaced:

| Path | Contents |
| --- | --- |
| `saves/<ServerMap>/worlds_local/` | World files and the game's automatic backups. |
| `saves/<ServerMap>/` | `adminlist.txt`, `bannedlist.txt` and `permittedlist.txt`. |
| `BepInEx/plugins/<ModName>/` | Installed mods. |
| `BepInEx/config/` | Mod configuration files. Edit them here. |
| `BepInEx/LogOutput.log` | The modloader log. |
| `mod_profile.json` | The mods steamhydra installed, and their versions. |
| `.steamhydra_cache/mod_library.db` | The cached copy of the mod lists. |
| `valheim_start.sh`, `valheim_modded_start.sh` | The scripts that start the game. They are only written if missing, so delete them to pick up new versions from a newer image. |

To use a world from another server, stop this one, copy the world's folder from the other server's `worlds_local/` into `saves/<ServerMap>/worlds_local/`, and set `ServerMap` to the name of that folder.

## Auto updates

Updates are off by default. Turn them on with `--auto_updateserver` and `--auto_updatemods`, separately or together.

Every `--update_check_interval` seconds, which is 15 minutes by default, steamhydra does the following:

1. With `--auto_updateserver`, it compares the installed game build with the latest public build.
2. With `--auto_updatemods`, it refreshes the mod lists of all [mod sources](#mod-sources), at most once every 5 minutes, and compares each installed mod with the latest version.
3. If anything needs updating, it waits for the server to be empty, asking the Steam query port for the player count every 2 minutes. While it waits it repeats the check above on the same interval, so anything released in the meantime goes out in the same update.
4. Once the server is empty, it stops the game, which takes 3 minutes, applies the updates and starts the game again.

If the Steam query gets no answer, the server counts as empty and a warning is logged, so an update can go ahead with players connected if the query is failing.

### Unlisted servers

**On an unlisted server, updates and the daily restart do not wait for players to leave.** With `Public: 'false'` the game stops answering the Steam query port, so steamhydra cannot see who is connected and always counts the server as empty. Anyone online is disconnected when an update or daily restart happens.

### Updates at startup

The first update check runs one interval after the server starts, not at startup. A restart on its own therefore only applies updates in these cases:

* Mods in `Mods` are always brought in line with the cached mod lists. Add `--update_mods_on_start` to refresh those lists first.
* The game is updated with `--validate`, or with `--update_mods_on_start` and `--auto_updateserver` together.

### Failed updates

A game update that fails is retried with a full validate. If that fails too, a notification is sent and the update is tried again on the next check.

A mod download that keeps failing is left out and listed in a notification, and the other mods in that update still install. With `--auto_updatemods` the failed mod is retried about an hour later.

### Daily restart

Once the game has been running for 24 hours, steamhydra restarts it the next time the server is empty. This cannot be turned off, and it also happens with both update flags off. Restarting for an update resets the 24 hours.

### Crashes

Without `--auto_restart`, a game that crashes stays down until the next update or daily restart, while the container keeps running and logging warnings.

With `--auto_restart` the game is started again at the next status check. After the 10th crash in the life of a container steamhydra gives up and exits, so pair it with a compose `restart` policy, as in the example above.

## Mods

### Valheim Mods

Set `EnableMods: 'true'` and list your mods in `Mods`. Mods come from Strata hosts, [Thunderstore](https://thunderstore.io/c/valheim/) and [Hexium](https://valheim.hexium.gg/), see [Mod sources](#mod-sources).

```yaml
EnableMods: 'true'
Mods: 'RandyKnapp-EpicLoot,MidnightMods-ValheimArmory+1.2.3,Therzie-Wizardry'
```

Without `EnableMods: 'true'`, `Mods` is ignored and a warning is logged.

Spaces and line breaks around the commas are ignored, so a long list can be split over several lines:

```yaml
Mods: >-
  RandyKnapp-EpicLoot,
  MidnightMods-ValheimArmory,
  Therzie-Wizardry
```

Each entry can take one of these forms:

| Form | Example | Result |
| --- | --- | --- |
| `Author-ModName` | `RandyKnapp-EpicLoot` | That mod, at the latest version. **Use this form.** |
| `Author-ModName+version` | `RandyKnapp-EpicLoot+0.14.8` | That mod, pinned to a version. |
| `ModName` | `EpicLoot` | The highest rated mod containing that text. `EpicLoot` matches dozens of mods. |

An entry that is the full name of a mod always gets that mod. Anything else is a text search over all mod sources: if it matches more than one mod, the highest rated one is used and the logs show a `Multiple Mods detected` warning listing the others. An entry that matches nothing is logged and skipped, and the server still starts.

The author and mod name are in the mod's URL, for example `thunderstore.io/c/valheim/p/<Author>/<ModName>/`.

### Mod sources

The same mod is often on more than one site. Each mod is downloaded from the first of these sources that has it:

1. `strata`: the Strata hosts listed in `StrataHosts`, in the order they are listed. There are none by default.
2. `thunderstore`: [Thunderstore](https://thunderstore.io/c/valheim/).
3. `hexium`: [Hexium](https://valheim.hexium.gg/).

```yaml
StrataHosts: 'https://mods.example.com,https://mods.example.org'
```

A Strata host is given by its full address, including `https://` or `http://`. Mods run on your server, so use `http://` only for a host on the same machine or a private network.

Set `ModSources` to change the order. A source that is left out is not used, so this skips Strata and Hexium:

```yaml
ModSources: 'thunderstore'
```

* **The order decides, not the version.** A mod that is on a Strata host and on Thunderstore is installed at the Strata host's latest version, even if Thunderstore has a newer one.
* A pinned version comes from the first source that has that version.
* Dependencies and the modloader are found the same way.
* A source that cannot be reached keeps its cached list, so its mods do not move to another source during an outage. If its list was never read, mods that only it has are skipped, and are installed the next time the container starts with the source reachable.
* A mod that moves to another source is only downloaded again if the version there is different.
* Prereleases, such as `1.4.0-beta.2` on Hexium, are only installed when pinned, or when the mod has no full release.

A misspelled source or an address that is not usable stops steamhydra at startup with an error. Starting without the source would remove the mods that came from it.

### The list is the full set of mods

On every start, steamhydra makes the installed mods match `Mods`: it installs what is missing, moves mods to the requested version, and removes mods it installed that are no longer listed.

* Removing a mod deletes its folder in `BepInEx/plugins`. Its config in `BepInEx/config` is kept.
* Plugin folders you copied in by hand are left alone.
* `Mods: ''` removes every mod steamhydra installed. Deleting the `Mods` line instead skips mod management, so installed mods stay where they are and are not removed.

### Dependencies

**Dependency mods are automatically included!** You do not need to list the mods your listed mods depend on. They are installed at their latest version, not the version the mod asks for, and are removed once no listed mod needs them. To hold a dependency at a specific version, list it in `Mods` with a pin.

**Only one level of dependencies is followed.** If a dependency needs other mods of its own, list those too. For example, a mod that needs `RandyKnapp-EpicLoot` gets EpicLoot, but not the `ValheimModding-Jotunn` and `ValheimModding-JsonDotNET` that EpicLoot needs, unless you list them or list EpicLoot itself.

### Mod versions and the cached mod lists

"Latest" means the latest version in the cached mod lists, which is not always the latest on the site. The image ships with a snapshot of the Thunderstore list, copied to `.steamhydra_cache/mod_library.db` on first start. The list of any other source is read the first time the server starts with it. After that, the lists are only refreshed by `--update_mods_on_start` or `--auto_updatemods`.

Without either flag, unpinned mods stay at the versions in those lists, and mods released after them will not be found.

A pinned mod stays at its version. `--auto_updatemods` leaves it alone, and does not restart the server for it.

### Modloader

With mods enabled, BepInEx is installed automatically. `Modloader` defaults to `latest`. To pin a specific version, use for example `Modloader: '5.4.2333'`.

The modloader is only checked when the container starts, not during update checks. If its install fails, the server starts without mods and the install is tried again on the next start.

## Notifications

Set `DiscordHook` to a Discord webhook URL to get a message when:

* The game starts or stops.
* Mods are updated or removed, or fail to install.
* A game update or the modloader install fails.

If `DiscordHook` is left out or empty, for example when `DISC_HOOK` is missing from `.env`, no messages are sent.

## Development and Running Locally

The `docker-compose.yaml` in this repo is the development version of the example above. It builds the image from your checkout instead of pulling it, keeps the server in `./local-development-instance`, and uses debug-friendly flags such as `--status_interval=1` and `--validate=true`.

Running a local docker-compose environment can easily be done by:
```bash
rake build && docker-compose up --build
```
* This builds a new copy of the codebase, note that new files must be tracked by git to be included.
* This forces the docker-compose deployment to rebuild the dockerfile, which will pull in the relevant code.

`build_run_local.sh` does the same, and also clears old builds from `pkg` and recreates the container.

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/midnightsfx/steamhydra.


## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).
