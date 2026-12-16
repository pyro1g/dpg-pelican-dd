# dpg-pelican-dd

Pelican/Pterodactyl yolk for Source dedicated servers (TF2 etc.), based on Ubuntu 24.04.

```
ghcr.io/pyro1g/dpg-pelican-dd:latest
```

GitHub Actions builds and publishes the image on every push to `main`, on a weekly rebuild (Mondays) and on a manual run (Actions → Build and publish image → Run workflow).

## Map-whitelisted updates

Put a `maps.txt` in a server's root (`/home/container`), one stock map per line. On boot:

1. SteamCMD updates the Steamworks SDK redist (app 1007).
2. DepotDownloader updates the game. Stock `.bsp` files not listed in `maps.txt` are never re-downloaded.

Servers without `maps.txt` use the normal SteamCMD update. An **empty** `maps.txt` means "no stock maps" (for servers that only run custom maps).

| Env var | Default | Meaning |
|---|---|---|
| `AUTO_UPDATE` | `1` | `0` skips all updates |
| `VALIDATE` | unset | `1` = validate (with `maps.txt`, only the files you keep) |
| `MAPS_FILE` | `/home/container/maps.txt` | Whitelist path |
| `MAPS_PRUNE` | unset | `1` = delete unlisted stock maps after each update |
| `MIN_FREE_MB` | `2048` | Skip the game update below this much free space (app 1007 still updates) |
| `FIX_PERMISSIONS` | `1` | Every boot, set files/dirs owned by the server user to `FIX_PERMISSIONS_MODE`. `0` skips it |
| `FIX_PERMISSIONS_MODE` | `0775` | Mode applied by the permission repair |

The permission repair exists because DepotDownloader rewrites a changed file with default permissions and
doesn't restore the execute bit if the file was already executable, so a Valve update to `srcds_linux64`
etc. would otherwise stop the server from starting. Files owned by another user (e.g. root) can't be fixed
from inside the container; the console prints the host `chown` command for those.

Manual use inside the container: `srcds-update --list`, `srcds-update --prune`.

Don't use the panel's **Reinstall** on whitelisted servers: the egg's install script runs SteamCMD with `validate` and brings every map back.

`old/` holds the pre-whitelist Dockerfile and entrypoint for reference. CI doesn't build them.
